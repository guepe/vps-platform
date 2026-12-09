#!/usr/bin/env bash
# Odoo plugin: one fresh Odoo instance with its own PostgreSQL.
#   install [HOST] | status | backup-paths | prepare-backup | verify-restore
set -euo pipefail
die() { printf 'Error: %s\n' "$*" >&2; exit 1; }
log() { printf '%s\n' "$*"; }
# shellcheck disable=SC2034  # read by caddy.sh
ROOT="$(dirname "${VPS_PLATFORM_LIB}")"
# shellcheck source=/dev/null
. "${VPS_PLATFORM_LIB}/settings.sh"
# shellcheck source=/dev/null
. "${VPS_PLATFORM_LIB}/compose-check.sh"
# shellcheck source=/dev/null
. "${VPS_PLATFORM_LIB}/outdated.sh"
# shellcheck source=/dev/null
. "${VPS_PLATFORM_LIB}/caddy.sh"

SETTINGS="${APP_DIR}/settings.env"
KEYS="POSTGRES_IMAGE ODOO_IMAGE ODOO_ADDRESS ODOO_LIST_DB ODOO_MASTER_PASSWORD ODOO_HOST"
PROJECT="vps-platform-odoo"

IMAGE_DIR="${APP_DIR}/image"

# image_hash: a fingerprint of everything in the image recipe folder (names and contents).
image_hash() {
    python3 -I - "${IMAGE_DIR}" <<'PY'
import hashlib, os, sys
root = sys.argv[1]
h = hashlib.sha256()
for dirpath, dirs, files in os.walk(root):
    dirs.sort()
    for name in sorted(files):
        path = os.path.join(dirpath, name)
        h.update(os.path.relpath(path, root).encode() + b"\0")
        h.update(open(path, "rb").read() + b"\0")
print(h.hexdigest()[:12])
PY
}

# The image Odoo runs: one built from apps/odoo/image/ and named by its content when that
# folder holds a Dockerfile, otherwise the ODOO_IMAGE setting (default odoo:19.0).
resolve_run_image() {
    if [[ -f "${IMAGE_DIR}/Dockerfile" ]]; then
        ODOO_RUN_IMAGE="odoo-local:$(image_hash)"
    else
        ODOO_RUN_IMAGE="${ODOO_IMAGE:-odoo:19.0}"
    fi
}

odoo_env() {
    resolve_run_image
    export ODOO_UID ODOO_GID ODOO_APP_DIR="${APP_DIR}" ODOO_PROXY_NETWORK="${PROXY_NETWORK}" \
        POSTGRES_IMAGE ODOO_RUN_IMAGE ODOO_ADDRESS
    ODOO_UID="$(id -u)" ODOO_GID="$(id -g)"
}

# warn_image_pins: say, without blocking, what makes a rebuild differ from the first build.
warn_image_pins() {
    local from line n=0 file
    from="$(grep -m1 -iE '^FROM ' "${IMAGE_DIR}/Dockerfile" || true)"
    if [[ "${from}" != *@sha256:* ]]; then
        log "odoo: warning: the base image is not pinned by digest (${from:-no FROM line}): a rebuild may not give the same image. See: vps-platform plugin run odoo image-pins"
    fi
    for file in "${IMAGE_DIR}/addons-requirements.txt" "${IMAGE_DIR}/requirements.txt"; do
        [[ -f "${file}" ]] || continue
        while IFS= read -r line; do
            line="${line%%#*}"
            [[ "${line}" =~ [^[:space:]] ]] || continue
            [[ "${line}" != -* && "${line}" != *"=="* ]] && n=$((n + 1))
        done <"${file}"
    done
    if [[ "${n}" -gt 0 ]]; then
        log "odoo: warning: ${n} Python package(s) in the image recipe are not pinned with ==: a rebuild may install other versions."
    fi
}

# pin_recipe_base: write the digest of the local base image into the recipe's FROM line.
pin_recipe_base() {
    local from base digest new
    from="$(grep -m1 -iE '^FROM ' "${IMAGE_DIR}/Dockerfile" | awk '{print $2}')"
    base="${from%%@*}"
    digest="$(docker image inspect "${base}" --format '{{index .RepoDigests 0}}' 2>/dev/null </dev/null || true)"
    if [[ -z "${digest}" ]]; then
        log "odoo: the base image ${base} has no digest on this server: pull it first."
        return 0
    fi
    new="${base}@${digest#*@}"
    if [[ "${from}" == "${new}" ]]; then
        log "odoo: the recipe is already pinned to the current ${base}."
        return 0
    fi
    python3 -I - "${IMAGE_DIR}/Dockerfile" "${new}" <<'PY'
import re, sys
path, new = sys.argv[1], sys.argv[2]
s = open(path).read()
s = re.sub(r"(?im)^FROM\s+\S+", "FROM " + new, s, count=1)
open(path, "w").write(s)
PY
    log "odoo: the recipe is now pinned to ${new}"
}

# ensure_image: build the image from the recipe folder when it is missing here.
ensure_image() {
    [[ -f "${IMAGE_DIR}/Dockerfile" ]] || return 0
    resolve_run_image
    if docker image inspect "${ODOO_RUN_IMAGE}" >/dev/null 2>&1; then
        log "odoo: image ${ODOO_RUN_IMAGE} is already built."
        return 0
    fi
    warn_image_pins
    log "odoo: building image ${ODOO_RUN_IMAGE} from ${IMAGE_DIR}..."
    local out
    if ! out="$(docker build -t "${ODOO_RUN_IMAGE}" "${IMAGE_DIR}" 2>&1 </dev/null)"; then
        printf '%s\n' "${out}" | tail -n 15 >&2
        die "odoo: the image build failed (see the last lines above). It needs access to the internet for the base image and the Python packages."
    fi
    log "odoo: image ${ODOO_RUN_IMAGE} built."
}
compose() { odoo_env; docker compose --project-name "${PROJECT}" -f "${PLUGIN_DIR}/compose.yaml" --progress quiet "$@"; }
service_cid() { compose ps -q "$1" 2>/dev/null; }
rand() { head -c 32 /dev/urandom | base64 | tr -d '/+=\n'; }
load_settings() {
    POSTGRES_IMAGE="" ODOO_IMAGE="" ODOO_ADDRESS="" ODOO_LIST_DB="" ODOO_MASTER_PASSWORD="" ODOO_HOST=""
    settings_load "$1" "${KEYS}"
}
# addons_path_value: Odoo finds modules one level down in each addons path. The addons folder
# itself is one path, and so is every folder in it that holds modules (a cloned repository),
# so `git clone URL apps/odoo/addons/NAME` is enough. Hidden folders and names that could
# break the comma-separated list are left out.
addons_path_value() {
    local value="/mnt/extra-addons" d name m
    for d in "${APP_DIR}/addons"/*/; do
        [[ -d "${d}" ]] || continue
        name="$(basename "${d}")"
        [[ ! -f "${d}__manifest__.py" ]] || continue   # a module itself, found through the folder path
        if [[ ! "${name}" =~ ^[A-Za-z0-9._-]+$ ]]; then
            log "odoo: skipped the addons folder '${name}': use letters, digits, dot, dash and underscore only." >&2
            continue
        fi
        for m in "${d}"*/; do
            if [[ -f "${m}__manifest__.py" ]]; then
                value="${value},/mnt/extra-addons/${name}"
                break
            fi
        done
    done
    printf '%s' "${value}"
}

# The PostgreSQL client in the container uses the local socket, which trusts the container itself.
pg() { docker exec -i "$(service_cid postgres)" "$@"; }
list_databases() {
    pg psql -U odoo -d postgres -AtX -c \
        "SELECT datname FROM pg_database WHERE NOT datistemplate AND datname <> 'postgres' ORDER BY 1" </dev/null
}

case "${1:-}" in
    install | restore)
        # restore: the platform put the files back (settings, filestore, addons, dumps).
        # Start a new PostgreSQL with the restored password, load each dump, then start Odoo.
        restoring=0
        if [[ "${1}" == restore ]]; then
            restoring=1
            [[ -f "${SETTINGS}" && -s "${APP_DIR}/db_password" ]] || die "odoo: the restored settings or database password are missing."
        fi
        host="${2:-}"
        [[ -z "${host}" ]] || [[ "${host}" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ ]] || die "invalid host name '${host}'."
        command -v docker >/dev/null || die "Docker is not installed: run init first."
        mkdir -p "${APP_DIR}"
        load_settings "${SETTINGS}"
        POSTGRES_IMAGE="${POSTGRES_IMAGE:-postgres:16}"
        ODOO_IMAGE="${ODOO_IMAGE:-odoo:19.0}"
        ODOO_ADDRESS="${ODOO_ADDRESS:-127.0.0.1:8069}"
        ODOO_LIST_DB="${ODOO_LIST_DB:-yes}"
        [[ -z "${host}" ]] || ODOO_HOST="${host}"
        if [[ -z "${ODOO_MASTER_PASSWORD}" ]]; then
            ODOO_MASTER_PASSWORD="$(rand)"
            log "odoo: master password created."
        fi
        settings_save "${SETTINGS}" POSTGRES_IMAGE ODOO_IMAGE ODOO_ADDRESS ODOO_LIST_DB ODOO_MASTER_PASSWORD ODOO_HOST
        (umask 077 && mkdir -p "${APP_DIR}/filestore" "${APP_DIR}/addons")
        if [[ ! -s "${APP_DIR}/db_password" ]]; then
            (umask 077 && rand >"${APP_DIR}/db_password")
            log "odoo: database credentials created."
        fi
        # odoo.conf is generated from the settings each time; edit settings.env, not this file.
        listdb="True"
        [[ "${ODOO_LIST_DB}" == yes ]] || listdb="False"
        addons_path="$(addons_path_value)"
        (umask 077 && printf '[options]\nadmin_passwd = %s\nproxy_mode = True\nlist_db = %s\ndata_dir = /var/lib/odoo\naddons_path = %s\n' \
            "${ODOO_MASTER_PASSWORD}" "${listdb}" "${addons_path}" >"${APP_DIR}/odoo.conf.tmp")
        log "odoo: addons: ${addons_path//\/mnt\/extra-addons/addons}"
        conf_changed=1
        if [[ -f "${APP_DIR}/odoo.conf" ]] && cmp -s "${APP_DIR}/odoo.conf.tmp" "${APP_DIR}/odoo.conf"; then conf_changed=0; fi
        mv "${APP_DIR}/odoo.conf.tmp" "${APP_DIR}/odoo.conf"
        odoo_env
        ensure_image
        pull_missing_images "${POSTGRES_IMAGE}"
        [[ -f "${IMAGE_DIR}/Dockerfile" ]] || pull_missing_images "${ODOO_IMAGE}"
        compose_check_ports "${PLUGIN_DIR}/compose.yaml"
        compose up -d --wait postgres >/dev/null
        if [[ "${restoring}" -eq 1 ]]; then
            n=0
            for dump in "${APP_DIR}"/dumps/*.dump; do
                [[ -s "${dump}" ]] || continue
                db="$(basename "${dump}" .dump)"
                # A marker (not part of the backup) says a load is under way: if it is still
                # there, the earlier load was cut short and that half-loaded database is rebuilt.
                marker="${APP_DIR}/.restoring-${db}"
                if [[ -n "$(pg psql -U odoo -d postgres -AtX -c "SELECT 1 FROM pg_database WHERE datname='${db}'" </dev/null)" ]]; then
                    if [[ -e "${marker}" ]]; then
                        log "odoo: an earlier load of ${db} was interrupted: the database is loaded again."
                        pg dropdb --force -U odoo "${db}" </dev/null
                    else
                        log "odoo: database ${db} already exists: its dump was not loaded."
                        n=$((n + 1))
                        continue
                    fi
                fi
                : >"${marker}"
                pg createdb -U odoo "${db}" </dev/null
                pg pg_restore -U odoo --no-owner -d "${db}" <"${dump}"
                rm -f "${marker}"
                log "odoo: database ${db} restored from its dump."
                n=$((n + 1))
            done
            if [[ "${n}" -eq 0 ]] && grep -q '^database=' "${APP_DIR}/inventory.txt" 2>/dev/null; then
                die "odoo: the inventory lists a database but the backup holds no dump."
            fi
        fi
        compose up -d --wait >/dev/null
        # Odoo reads its configuration only at start: restart it when the file changed.
        if [[ "${conf_changed}" -eq 1 && -n "$(service_cid odoo || true)" ]]; then compose restart odoo >/dev/null; fi
        compose up -d --wait >/dev/null
        if [[ -n "${ODOO_HOST}" ]]; then
            caddy_publish odoo "${ODOO_HOST}" odoo-app:8069 >/dev/null
            if [[ "${restoring}" -eq 1 ]]; then
                log "odoo: recovered and ready at https://${ODOO_HOST}"
            else
                if [[ -n "$(list_databases || true)" ]]; then
                    log "odoo: ready at https://${ODOO_HOST}"
                else
                    log "odoo: ready at https://${ODOO_HOST} — create the database in the browser with the master password."
                fi
            fi
        else
            log "odoo: ready at http://${ODOO_ADDRESS} (this server only). Add a public route: plugin install odoo HOST"
        fi
        ;;
    status)
        [[ -f "${SETTINGS}" ]] || die "odoo is not installed."
        load_settings "${SETTINGS}"
        for svc in postgres odoo; do
            cid="$(service_cid "${svc}" || true)"
            [[ -n "${cid}" ]] || die "odoo: ${svc} is not running."
            health="$(docker inspect --format '{{.State.Health.Status}}' "${cid}")"
            [[ "${health}" == healthy ]] || die "odoo: ${svc} is ${health}."
        done
        dbs="$(list_databases | wc -l | tr -d ' ')"
        log "odoo: ready"
        log "  private access: http://${ODOO_ADDRESS} (this server only)"
        log "  public route:   ${ODOO_HOST:+https://${ODOO_HOST}}"
        log "  databases:      ${dbs} (create one in the browser if there is none)"
        log "  master password: in ${SETTINGS}"
        ;;
    images)
        load_settings "${SETTINGS}"
        printf '%s\n' "${POSTGRES_IMAGE:-postgres:16}"
        if [[ -f "${IMAGE_DIR}/Dockerfile" ]]; then
            base="$(grep -m1 -iE '^FROM ' "${IMAGE_DIR}/Dockerfile" | awk '{print $2}')"
            printf '%s\n' "${base%%@*}"
        else
            printf '%s\n' "${ODOO_IMAGE:-odoo:19.0}"
        fi
        ;;
    outdated)
        load_settings "${SETTINGS}"
        outdated_images vps-platform-odoo
        if [[ -f "${IMAGE_DIR}/Dockerfile" ]]; then
            from="$(grep -m1 -iE '^FROM ' "${IMAGE_DIR}/Dockerfile" | awk '{print $2}')"
            base="${from%%@*}"
            digest="$(docker image inspect "${base}" --format '{{index .RepoDigests 0}}' 2>/dev/null </dev/null || true)"
            # The recipe is pinned to a base that is no longer the current one.
            if [[ -n "${digest}" && "${from}" != "${base}@${digest#*@}" ]]; then
                printf '%s %s %s\n' "${base}" "recipe:${from#*@}" "current:${digest#*@}"
            fi
        fi
        ;;
    update)
        # The images were pulled. With a recipe, pin it to the new base and rebuild; then recreate.
        [[ -f "${SETTINGS}" ]] || die "odoo is not installed."
        load_settings "${SETTINGS}"
        if [[ -f "${IMAGE_DIR}/Dockerfile" ]]; then pin_recipe_base; fi
        exec "$0" install
        ;;
    image-update)
        # Pull the base image of the recipe, pin the recipe to it, rebuild and restart Odoo.
        [[ -f "${IMAGE_DIR}/Dockerfile" ]] || die "odoo: no image recipe: run 'vps-platform plugin run odoo image-init' first."
        base="$(grep -m1 -iE '^FROM ' "${IMAGE_DIR}/Dockerfile" | awk '{print $2}')"
        docker pull -q "${base%%@*}" >/dev/null </dev/null || die "odoo: could not pull ${base%%@*}."
        pin_recipe_base
        exec "$0" install
        ;;
    image-rollback)
        # image-rollback sha256:DIGEST: set the recipe's base image back to that digest and rebuild.
        # (An update of a recipe changes its FROM line; `vps-platform update` prints this command.)
        digest="${2:-}"
        [[ "${digest}" =~ ^sha256:[0-9a-f]{64}$ ]] || die "usage: vps-platform plugin run odoo image-rollback sha256:DIGEST (the digest is in ${PLATFORM_DIR}/updates.log)"
        [[ -f "${IMAGE_DIR}/Dockerfile" ]] || die "odoo: no image recipe."
        from="$(grep -m1 -iE '^FROM ' "${IMAGE_DIR}/Dockerfile" | awk '{print $2}')"
        python3 -I - "${IMAGE_DIR}/Dockerfile" "${from%%@*}@${digest}" <<'PY'
import re, sys
path, new = sys.argv[1], sys.argv[2]
s = open(path).read()
s = re.sub(r"(?im)^FROM\s+\S+", "FROM " + new, s, count=1)
open(path, "w").write(s)
PY
        log "odoo: the recipe is back on ${from%%@*}@${digest}"
        exec "$0" install
        ;;
    remove-plan)
        [[ -z "${2:-}" ]] || exit 65   # no items: only the whole application can be removed
        log "  - stop and delete the Odoo and PostgreSQL containers"
        log "  - delete the PostgreSQL volume (the databases are in the final backup)"
        log "  - unpublish the public route of Odoo, if any"
        ;;
    remove)
        [[ -z "${2:-}" ]] || exit 65   # no items: only the whole application can be removed
        [[ -n "${REMOVED_DIR:-}" ]] || die "odoo: REMOVED_DIR is missing."
        load_settings "${SETTINGS}"
        POSTGRES_IMAGE="${POSTGRES_IMAGE:-postgres:16}"
        compose down -v --remove-orphans >/dev/null 2>&1 || true
        caddy_unpublish odoo >/dev/null
        mv "${APP_DIR}" "${REMOVED_DIR}/odoo"
        log "odoo: removed."
        ;;
    image-init)
        # Start an image recipe in apps/odoo/image/ (Dockerfile and addons-requirements.txt).
        [[ ! -f "${IMAGE_DIR}/Dockerfile" ]] || die "odoo: ${IMAGE_DIR}/Dockerfile already exists."
        mkdir -p "${IMAGE_DIR}"
        cp "${PLUGIN_DIR}/image-template/Dockerfile" "${PLUGIN_DIR}/image-template/addons-requirements.txt" "${IMAGE_DIR}/"
        log "odoo: image recipe created in ${IMAGE_DIR}. Edit it, then run: vps-platform plugin install odoo"
        ;;
    image-pins)
        # Suggest the lines that make a rebuild repeatable: the base image digest and the package versions.
        [[ -f "${IMAGE_DIR}/Dockerfile" ]] || die "odoo: no image recipe: run 'vps-platform plugin run odoo image-init' first."
        base="$(grep -m1 -iE '^FROM ' "${IMAGE_DIR}/Dockerfile" | awk '{print $2}')"
        base="${base%%@*}"
        digest="$(docker image inspect "${base}" --format '{{index .RepoDigests 0}}' 2>/dev/null </dev/null || true)"
        if [[ -n "${digest}" ]]; then
            log "Base image, in the Dockerfile:"
            log "  FROM ${digest}"
        else
            log "The base image ${base} is not on this server: pull it first (docker pull ${base}), then run this again."
        fi
        resolve_run_image
        if docker image inspect "${ODOO_RUN_IMAGE}" >/dev/null 2>&1; then
            log "Python packages, in addons-requirements.txt (versions installed in ${ODOO_RUN_IMAGE}):"
            docker run --rm --entrypoint pip3 "${ODOO_RUN_IMAGE}" freeze </dev/null 2>/dev/null |
                python3 -I -c '
import re, sys
want = set()
for f in sys.argv[1:]:
    try:
        lines = open(f).read().splitlines()
    except OSError:
        continue
    for l in lines:
        l = l.split("#")[0].strip()
        m = re.match(r"[A-Za-z0-9_.-]+", l)
        if m and not l.startswith("-"):
            want.add(re.sub(r"[-_.]+", "-", m.group(0)).lower())
for l in sys.stdin:
    name = re.split(r"==|@", l.strip())[0]
    if re.sub(r"[-_.]+", "-", name).lower() in want:
        print("  " + l.strip())
' "${IMAGE_DIR}/addons-requirements.txt" "${IMAGE_DIR}/requirements.txt"
        else
            log "Build the image first (plugin install odoo) to see the installed package versions."
        fi
        ;;
    backup-paths)
        printf '%s\n' "${SETTINGS}" "${APP_DIR}/db_password" "${APP_DIR}/odoo.conf" "${APP_DIR}/addons" \
            "${APP_DIR}/filestore" "${APP_DIR}/dumps" "${APP_DIR}/inventory.txt"
        # The image recipe, when there is one: a recovery builds the same image from it.
        [[ ! -f "${IMAGE_DIR}/Dockerfile" ]] || printf '%s\n' "${IMAGE_DIR}"
        ;;
    prepare-backup)
        # One consistent dump per database (custom format), written before the filestore is copied.
        [[ -f "${SETTINGS}" ]] || die "odoo is not installed."
        load_settings "${SETTINGS}"
        [[ -n "$(service_cid postgres || true)" ]] || die "PostgreSQL is not running: cannot dump the databases."
        mkdir -p "${APP_DIR}/dumps"
        inv="$(mktemp "${APP_DIR}/inventory.XXXXXX")"
        pgver="$(pg psql -U odoo -d postgres -AtX -c 'SHOW server_version' </dev/null)"
        odver="$(docker exec "$(service_cid odoo)" odoo --version 2>/dev/null | tr -d '\r' || true)"
        resolve_run_image
        printf '# database, public host, Odoo, PostgreSQL, image\n' >"${inv}"
        rm -f "${APP_DIR}"/dumps/*.dump
        while IFS= read -r db; do
            [[ -n "${db}" ]] || continue
            (umask 077 && pg pg_dump -U odoo --format=custom "${db}" </dev/null >"${APP_DIR}/dumps/${db}.dump.tmp")
            [[ -s "${APP_DIR}/dumps/${db}.dump.tmp" ]] || die "the dump of ${db} is empty."
            mv "${APP_DIR}/dumps/${db}.dump.tmp" "${APP_DIR}/dumps/${db}.dump"
            printf 'database=%s host=%s odoo=%s postgres=%s image=%s\n' "${db}" "${ODOO_HOST:--}" "${odver:-unknown}" "${pgver}" "${ODOO_RUN_IMAGE}" >>"${inv}"
        done < <(list_databases)
        if [[ -f "${IMAGE_DIR}/Dockerfile" ]]; then
            printf 'recipe=%s base=%s\n' "${ODOO_RUN_IMAGE}" "$(grep -m1 -iE '^FROM ' "${IMAGE_DIR}/Dockerfile" | awk '{print $2}')" >>"${inv}"
        fi
        # The version of every module found in the addons folders (the .git folders are not needed for this).
        python3 -I - "${APP_DIR}/addons" >>"${inv}" <<'PY'
import ast, os, sys
root = sys.argv[1]
for dirpath, dirs, files in os.walk(root):
    depth = os.path.relpath(dirpath, root).count(os.sep) if dirpath != root else -1
    dirs[:] = sorted(d for d in dirs if not d.startswith(".") and depth < 1)
    if "__manifest__.py" in files and dirpath != root:
        try:
            version = ast.literal_eval(open(os.path.join(dirpath, "__manifest__.py")).read()).get("version", "unknown")
        except Exception:
            version = "unknown"
        rel = os.path.relpath(dirpath, root)
        print("module=%s version=%s in=%s" % (os.path.basename(dirpath), version, os.path.dirname(rel) or "."))
PY
        for a in "${APP_DIR}"/addons/*/; do
            [[ -d "${a}.git" ]] || continue
            printf 'addon=%s commit=%s\n' "$(basename "${a}")" "$(git -C "${a}" rev-parse HEAD 2>/dev/null || echo unknown)" >>"${inv}"
        done
        chmod 600 "${inv}"
        mv "${inv}" "${APP_DIR}/inventory.txt"
        ;;
    verify-restore)
        # Restore every dump into a throwaway PostgreSQL with no network, then read it back.
        rdir="${RESTORED_APP_DIR}"
        [[ -f "${rdir}/inventory.txt" ]] || die "odoo: the restored inventory is missing."
        POSTGRES_IMAGE="postgres:16"
        settings_load "${rdir}/settings.env" "${KEYS}"
        [[ -d "${rdir}/filestore" ]] || die "odoo: the restored filestore directory is missing."
        if grep -q '^database=.* image=odoo-local:' "${rdir}/inventory.txt" && [[ ! -f "${rdir}/image/Dockerfile" ]]; then
            die "odoo: the instance ran an image built from a recipe, but the recipe is missing from the backup."
        fi
        name="${RESTORE_PROJECT}-postgres"
        trap 'docker rm -f "${name}" >/dev/null 2>&1 || true' EXIT
        docker rm -f "${name}" >/dev/null 2>&1 || true
        docker run -d --name "${name}" --network none -e POSTGRES_HOST_AUTH_METHOD=trust -e POSTGRES_USER=odoo \
            --tmpfs /var/lib/postgresql/data "${POSTGRES_IMAGE}" >/dev/null
        ready=0
        for _ in $(seq 1 60); do
            # The image starts a temporary server to initialize, then the real one: wait for the second.
            if [[ "$(docker logs "${name}" 2>&1 | grep -c 'ready to accept connections')" -ge 2 ]]; then ready=1; break; fi
            sleep 2
        done
        [[ "${ready}" -eq 1 ]] || die "odoo: the throwaway PostgreSQL did not start."
        count=0
        for dump in "${rdir}"/dumps/*.dump; do
            [[ -s "${dump}" ]] || continue
            db="$(basename "${dump}" .dump)"
            docker exec "${name}" createdb -U odoo "${db}"
            docker exec -i "${name}" pg_restore -U odoo --no-owner -d "${db}" <"${dump}"
            users="$(docker exec "${name}" psql -U odoo -d "${db}" -AtX -c 'SELECT count(*) FROM res_users')"
            modules="$(docker exec "${name}" psql -U odoo -d "${db}" -AtX -c "SELECT count(*) FROM ir_module_module WHERE state='installed'")"
            partners="$(docker exec "${name}" psql -U odoo -d "${db}" -AtX -c 'SELECT count(*) FROM res_partner')"
            company="$(docker exec "${name}" psql -U odoo -d "${db}" -AtX -c 'SELECT name FROM res_company ORDER BY id LIMIT 1')"
            log "       odoo: ${db}: ${users} user(s), ${partners} partner(s), ${modules} installed module(s), company '${company}'."
            count=$((count + 1))
        done
        if [[ "${count}" -eq 0 ]]; then
            # A fresh instance with no database yet is valid, but it must say so in its inventory.
            if grep -q '^database=' "${rdir}/inventory.txt"; then die "odoo: the inventory lists a database but no dump was restored."; fi
            log "       odoo: no database yet (nothing to restore)."
        fi
        ;;
    *) printf 'unsupported command\n' >&2; exit 64 ;;
esac
