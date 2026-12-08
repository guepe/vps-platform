#!/usr/bin/env bash
# WordPress plugin: any number of sites on one shared MariaDB.
#   install SITE [HOST]   add (or update) a site; the first one starts MariaDB
#   status | backup-paths | prepare-backup | verify-restore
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
SITES_DIR="${APP_DIR}/sites"
DB_NETWORK="${WP_DB_NETWORK_NAME:-vps-platform-wordpress-db}"
KEYS="MARIADB_IMAGE WORDPRESS_IMAGE WORDPRESS_CLI_IMAGE"
SITE_KEYS="WP_HOST WP_TABLE_PREFIX"

wp_env() {
    export WP_UID WP_GID WP_APP_DIR="${APP_DIR}" WP_DB_NETWORK="${DB_NETWORK}" \
        WP_PROXY_NETWORK="${PROXY_NETWORK}" WP_PLUGIN_DIR="${PLUGIN_DIR}" \
        MARIADB_IMAGE WORDPRESS_IMAGE WORDPRESS_CLI_IMAGE
    WP_UID="${WP_RUN_UID:-$(id -u)}" WP_GID="${WP_RUN_GID:-$(id -g)}"
}
db_compose() { wp_env; docker compose --project-name vps-platform-wordpress-db -f "${PLUGIN_DIR}/mariadb.yaml" --progress quiet "$@"; }
site_compose() { # SITE ARGS...
    local site="$1"
    shift
    wp_env
    WP_SITE="${site}" WP_SITE_DIR="${SITES_DIR}/${site}" WP_DB_NAME="$(db_name "${site}")" WP_TABLE_PREFIX="$(site_prefix "${site}")" \
        docker compose --project-name "vps-platform-wp-${site}" -f "${PLUGIN_DIR}/site.yaml" --progress quiet "$@"
}
db_name() { printf 'wp_%s' "${1//-/_}"; }
# The table prefix of a site: "wp_" unless an imported site used another one.
site_prefix() {
    local WP_HOST="" WP_TABLE_PREFIX=""
    [[ ! -f "${SITES_DIR}/$1/settings.env" ]] || settings_load "${SITES_DIR}/$1/settings.env" "${SITE_KEYS}"
    printf '%s' "${WP_TABLE_PREFIX:-wp_}"
}
db_cid() { db_compose ps -q mariadb 2>/dev/null; }
# Run the MariaDB client as root in the container; the password never leaves the container.
db_root() { docker exec -i "$(db_cid)" sh -c 'MYSQL_PWD="$(cat /run/secrets/mariadb_root_password)" exec mariadb -uroot "$@"' sh "$@"; }
db_root_dump() { docker exec -i "$(db_cid)" sh -c 'MYSQL_PWD="$(cat /run/secrets/mariadb_root_password)" exec mariadb-dump -uroot "$@"' sh "$@"; }

rand() { head -c 32 /dev/urandom | base64 | tr -d '/+=\n'; }
list_sites() { local d; for d in "${SITES_DIR}"/*/; do [[ -d "${d}" ]] && basename "${d}"; done; return 0; }
valid_site() { [[ "$1" =~ ^[a-z][a-z0-9-]{0,30}$ ]]; }
valid_host() { [[ "$1" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ ]]; }

load_main() {
    MARIADB_IMAGE="" WORDPRESS_IMAGE="" WORDPRESS_CLI_IMAGE=""
    settings_load "${SETTINGS}" "${KEYS}"
    WORDPRESS_CLI_IMAGE="${WORDPRESS_CLI_IMAGE:-wordpress:cli}"
}

ensure_db() {
    local cid
    mkdir -p "${APP_DIR}"
    load_main
    MARIADB_IMAGE="${MARIADB_IMAGE:-mariadb:11.4}"
    WORDPRESS_IMAGE="${WORDPRESS_IMAGE:-wordpress:6-apache}"
    settings_save "${SETTINGS}" MARIADB_IMAGE WORDPRESS_IMAGE WORDPRESS_CLI_IMAGE
    (umask 077 && mkdir -p "${APP_DIR}/mariadb/data" "${SITES_DIR}")
    if [[ ! -s "${APP_DIR}/mariadb/root_password" ]]; then
        (umask 077 && rand >"${APP_DIR}/mariadb/root_password")
        log "wordpress: database administrator password created."
    fi
    docker network inspect "${DB_NETWORK}" >/dev/null 2>&1 || docker network create "${DB_NETWORK}" >/dev/null
    cid="$(db_cid || true)"
    if [[ -z "${cid}" ]]; then
        wp_env
        pull_missing_images "${MARIADB_IMAGE}"
        compose_check_ports "${PLUGIN_DIR}/mariadb.yaml"
        db_compose up -d --wait >/dev/null
        log "wordpress: MariaDB started."
    fi
}

# create_db_user SITE: database, user and password limited to that database.
create_db_user() {
    local site="$1" db pw pattern
    db="$(db_name "${site}")"
    pw="$(cat "${SITES_DIR}/${site}/db_password")"
    pattern="${db//_/\\_}"   # "_" is a wildcard in GRANT: escape it so the right is for this database only
    db_root <<SQL
CREATE DATABASE IF NOT EXISTS \`${db}\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER IF NOT EXISTS '${db}'@'%' IDENTIFIED BY '${pw}';
ALTER USER '${db}'@'%' IDENTIFIED BY '${pw}';
REVOKE ALL PRIVILEGES, GRANT OPTION FROM '${db}'@'%';
GRANT ALL PRIVILEGES ON \`${pattern}\`.* TO '${db}'@'%';
FLUSH PRIVILEGES;
SQL
}

# import_dump SITE: load the site's dump, but never over a database that already has data.
# A marker (not part of the backup) says an import is under way: if it is still there, the
# earlier import was cut short, so that half-loaded database is dropped and loaded again.
import_dump() {
    local site="$1" db dump tables marker
    db="$(db_name "${site}")"
    dump="${APP_DIR}/dumps/${site}/db.sql"
    marker="${APP_DIR}/.importing-${site}"
    [[ -s "${dump}" ]] || die "wordpress: ${site}: its database dump is missing from the backup."
    tables="$(db_root -N -e "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='${db}'" </dev/null)"
    if [[ "${tables}" != 0 ]]; then
        if [[ ! -e "${marker}" ]]; then
            log "wordpress: ${site}: database ${db} already has data: the dump was not imported."
            return 0
        fi
        log "wordpress: ${site}: an earlier import was interrupted (${tables} table(s) loaded): the database is loaded again."
        db_root -e "DROP DATABASE \`${db}\`; CREATE DATABASE \`${db}\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci" </dev/null
    fi
    : >"${marker}"
    db_root "${db}" <"${dump}"
    rm -f "${marker}"
    log "wordpress: ${site}: database restored from its dump."
}

# bring_up_site SITE HOST RESTORING: credentials, database user, (dump), container, route.
bring_up_site() {
    local site="$1" host="$2" restoring="$3" sdir
    sdir="${SITES_DIR}/${site}"
    (umask 077 && mkdir -p "${sdir}/html")
    if [[ ! -s "${sdir}/db_password" ]]; then
        [[ "${restoring}" -eq 0 ]] || die "wordpress: ${site}: its database password is missing from the backup."
        (umask 077 && rand >"${sdir}/db_password")
        log "wordpress: ${site}: database credentials created."
    fi
    create_db_user "${site}"
    [[ "${restoring}" -eq 0 ]] || import_dump "${site}"
    WP_HOST="" WP_TABLE_PREFIX=""
    if [[ -f "${sdir}/settings.env" ]]; then settings_load "${sdir}/settings.env" "${SITE_KEYS}"; fi
    [[ -z "${host}" ]] || WP_HOST="${host}"
    WP_TABLE_PREFIX="${WP_TABLE_PREFIX:-wp_}"
    settings_save "${sdir}/settings.env" WP_HOST WP_TABLE_PREFIX
    wp_env
    pull_missing_images "${WORDPRESS_IMAGE}"
    WP_SITE="${site}" WP_SITE_DIR="${sdir}" WP_DB_NAME="$(db_name "${site}")" compose_check_ports "${PLUGIN_DIR}/site.yaml"
    site_compose "${site}" up -d --wait >/dev/null
    if [[ -n "${WP_HOST}" ]]; then
        caddy_publish "wp-${site}" "${WP_HOST}" "wp-${site}:80" >/dev/null
        if [[ "${restoring}" -eq 1 ]]; then
            log "wordpress: ${site}: recovered and ready at https://${WP_HOST}"
        else
            log "wordpress: ${site}: ready at https://${WP_HOST} — finish the setup in the browser."
        fi
    else
        log "wordpress: ${site}: running, with no public route yet. Add one: plugin install wordpress ${site} HOST"
    fi
}

# remove_site SITE: one site out of service. Its container goes, its route and its database
# and user are dropped, its files and dump are moved to REMOVED_DIR (nothing is deleted).
remove_site() {
    local site="$1" db
    valid_site "${site}" || die "invalid site name '${site}'."
    [[ -d "${SITES_DIR}/${site}" ]] || die "wordpress: no site named '${site}'."
    db="$(db_name "${site}")"
    site_compose "${site}" down >/dev/null 2>&1 || true
    caddy_unpublish "wp-${site}" >/dev/null
    if [[ -n "$(db_cid || true)" ]]; then
        db_root <<SQL
DROP DATABASE IF EXISTS \`${db}\`;
DROP USER IF EXISTS '${db}'@'%';
FLUSH PRIVILEGES;
SQL
    fi
    mkdir -p "${REMOVED_DIR}/${site}"
    mv "${SITES_DIR}/${site}" "${REMOVED_DIR}/${site}/site"
    if [[ -d "${APP_DIR}/dumps/${site}" ]]; then mv "${APP_DIR}/dumps/${site}" "${REMOVED_DIR}/${site}/dump"; fi
    for prev in "${APP_DIR}/import-previous/${site}-"*; do
        [[ -e "${prev}" ]] || continue
        mkdir -p "${REMOVED_DIR}/${site}/import-previous"
        mv "${prev}" "${REMOVED_DIR}/${site}/import-previous/"
    done
    log "wordpress: site '${site}' removed."
}

# --- import: replace a site's database and files with those of an existing site ---

# decompressor FILE: the command that reads FILE, chosen from its first bytes, not its extension.
decompressor() {
    local magic command
    magic="$(head -c 6 "$1" | od -An -tx1 | tr -d ' \n')"
    case "${magic}" in
        1f8b*) command="gzip -dc" ;;
        425a68*) command="bzip2 -dc" ;;
        fd377a585a00*) command="xz -dc" ;;
        504b0304*) die "$1: zip is not supported. Convert it: unzip site.zip -d site && tar -czf site.tar.gz -C site ." ;;
        *) command="cat" ;;
    esac
    command -v "${command%% *}" >/dev/null || die "$1: ${command%% *} is missing on this server (apt install ${command%% *})."
    printf '%s' "${command}"
}

# import_site SITE ARCHIVE REPLACE DUMP...   (several dumps are applied in the given order,
# for example an export split into a structure file and a data file)
# The backticks in the sed and grep patterns are literal SQL identifiers.
# shellcheck disable=SC2016
import_site() {
    local site="$1" archive="$2" replace="$3"
    shift 3
    local dumps=("$@") dump
    local sdir="${SITES_DIR}/${site}" db password cmd tables prefix tmp prev src version signature
    local areader=() reader=() formats=""
    valid_site "${site}" || die "invalid site name '${site}'."
    [[ -d "${sdir}/html" ]] || die "wordpress: no site named '${site}'. Create it first: plugin install wordpress ${site} [HOST]"
    for dump in "${dumps[@]}"; do [[ -f "${dump}" ]] || die "dump not found: ${dump}"; done
    [[ -f "${archive}" ]] || die "archive not found: ${archive}"
    db="$(db_name "${site}")"

    # Formats are checked BEFORE anything is touched: an unreadable file must never empty a database.
    for dump in "${dumps[@]}"; do
        cmd="$(decompressor "${dump}")" || exit 1
        read -ra reader <<<"${cmd}"
        formats="${formats}${formats:+, }${reader[*]}"
        signature="$({ "${reader[@]}" "${dump}" 2>/dev/null || true; } | head -c 4096 | tr -dc '\0' | wc -c | tr -d ' ')"
        [[ "${signature}" == 0 ]] || die "${dump} does not look like an SQL dump (binary content after decompression)."
    done
    cmd="$(decompressor "${archive}")" || exit 1
    read -ra areader <<<"${cmd}"
    signature="$({ "${areader[@]}" "${archive}" 2>/dev/null || true; } | head -c 263 | tail -c 6 | tr -d '\0 ')"
    [[ "${signature}" == ustar ]] || die "${archive} is not a tar archive (.tar, .tar.gz, .tar.bz2 or .tar.xz)."
    log "wordpress: ${site}: formats recognised (${#dumps[@]} dump(s): ${formats}; archive: ${areader[*]})."

    # dump_stream: every dump, decompressed, one after the other.
    dump_stream() {
        local d c r
        for d in "${dumps[@]}"; do
            c="$(decompressor "${d}")"
            read -ra r <<<"${c}"
            "${r[@]}" "${d}"
        done
    }

    load_main
    [[ -n "$(db_cid || true)" ]] || die "wordpress: MariaDB is not running."
    tables="$(db_root -N -e "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='${db}'" </dev/null)"
    if [[ "${tables}" != 0 && "${replace}" -ne 1 ]]; then
        die "wordpress: ${site} already has data (${tables} tables). Add --replace to replace its database and files; a copy of the current ones is kept."
    fi

    # The table prefix must be the one of the original site.
    prefix="$({ dump_stream | grep -m1 -oE 'CREATE TABLE `[A-Za-z0-9_]*options`' | sed -E 's/CREATE TABLE `(.*)options`/\1/'; } || true)"
    if [[ -n "${prefix}" ]]; then
        log "wordpress: ${site}: table prefix of the dump: ${prefix}"
    else
        prefix="$(site_prefix "${site}")"
        log "wordpress: ${site}: no table prefix found in the dump, keeping ${prefix}"
    fi
    if { dump_stream | grep -qiE 'ENGINE=(MyISAM|Aria)'; } 2>/dev/null; then
        log "wordpress: ${site}: warning: the dump has non-transactional tables (MyISAM or Aria)."
    fi

    # Files: extract first, so a bad archive fails before the site is touched.
    tmp="$(mktemp -d "${APP_DIR}/import-tmp.XXXXXX")"
    # Expanded now: tmp is local to this function and gone when the trap fires.
    # shellcheck disable=SC2064
    trap "rm -rf '${tmp}'" EXIT
    "${areader[@]}" "${archive}" | tar -xf - -C "${tmp}"
    version="$(find "${tmp}" -maxdepth 4 -path '*/wp-includes/version.php' | head -n 1)"
    if [[ -n "${version}" ]]; then
        src="$(dirname "$(dirname "${version}")")"
        log "wordpress: ${site}: complete site found in the archive (${src#"${tmp}"})."
    else
        src="$(find "${tmp}" -maxdepth 3 -type d -name wp-content | head -n 1)"
        if [[ -z "${src}" && ( -d "${tmp}/plugins" || -d "${tmp}/themes" || -d "${tmp}/uploads" ) ]]; then src="${tmp}"; fi
        [[ -n "${src}" ]] || die "${archive} holds neither a WordPress site nor a wp-content folder."
        log "wordpress: ${site}: only wp-content found in the archive (${src#"${tmp}"})."
    fi

    prev="${APP_DIR}/import-previous/${site}-$(date -u +%Y%m%dT%H%M%SZ)"
    (umask 077 && mkdir -p "${prev}")
    log "wordpress: ${site}: stopping the site during the import."
    site_compose "${site}" stop wordpress >/dev/null 2>&1 || true
    if [[ "${tables}" != 0 ]]; then
        (umask 077 && db_root_dump --single-transaction --quick --routines --events --triggers --default-character-set=utf8mb4 "${db}" </dev/null >"${prev}/db.sql")
        log "wordpress: ${site}: current database saved in ${prev}/db.sql"
    fi

    # Database: recreated empty, loaded as the site's own user (the dump can only act on its database).
    # CREATE DATABASE / USE lines and DEFINER clauses of the old host are removed.
    db_root <<SQL
DROP DATABASE IF EXISTS \`${db}\`;
SQL
    create_db_user "${site}"
    password="$(cat "${sdir}/db_password")"
    log "wordpress: ${site}: importing the database."
    if ! { dump_stream | sed -E -e '/^(CREATE DATABASE|USE) /d' -e 's/DEFINER=`[^`]*`@`[^`]*`//g' |
        MYSQL_PWD="${password}" docker exec -i -e MYSQL_PWD "$(db_cid)" mariadb -u"${db}" "${db}"; }; then
        log "wordpress: ${site}: the database import failed."
        db_root <<SQL
DROP DATABASE IF EXISTS \`${db}\`;
SQL
        create_db_user "${site}"
        if [[ -s "${prev}/db.sql" ]]; then
            db_root "${db}" <"${prev}/db.sql" && log "wordpress: ${site}: the previous database was put back."
        fi
        site_compose "${site}" up -d --wait >/dev/null 2>&1 || true
        die "wordpress: ${site}: import failed; nothing was changed."
    fi

    # Files: a complete site replaces everything except the platform's wp-config.php; otherwise only wp-content.
    # What was there is moved to ${prev}, not deleted.
    log "wordpress: ${site}: importing the files."
    if [[ -n "${version}" ]]; then
        mkdir -p "${prev}/html"
        find "${sdir}/html" -mindepth 1 -maxdepth 1 ! -name wp-config.php -exec mv {} "${prev}/html/" \;
        (cd "${src}" && tar -cf - --exclude=./wp-config.php .) | tar -xf - -C "${sdir}/html"
    else
        if [[ -d "${sdir}/html/wp-content" ]]; then mv "${sdir}/html/wp-content" "${prev}/wp-content"; fi
        cp -a "${src}" "${sdir}/html/wp-content"
    fi
    for f in .user.ini .htaccess; do
        if [[ -f "${sdir}/html/${f}" ]] && grep -qE 'auto_prepend_file|/home/|/var/www/vhosts/' "${sdir}/html/${f}"; then
            log "wordpress: ${site}: warning: ${f} holds a path of the old host; check it."
        fi
    done

    WP_HOST="" WP_TABLE_PREFIX=""
    settings_load "${sdir}/settings.env" "${SITE_KEYS}"
    WP_TABLE_PREFIX="${prefix}"
    settings_save "${sdir}/settings.env" WP_HOST WP_TABLE_PREFIX
    site_compose "${site}" up -d --wait >/dev/null
    log "wordpress: ${site}: import done. Previous database and files: ${prev} (delete it when you no longer need it)."
    log "wordpress: ${site}: if the address changes: vps-platform plugin run wordpress wp ${site} search-replace 'https://old.example' 'https://new.example' --skip-columns=guid"
}

case "${1:-}" in
    install)
        site="${2:-}" host="${3:-}"
        [[ -n "${site}" ]] || die "usage: vps-platform plugin install wordpress SITE [HOST]"
        valid_site "${site}" || die "invalid site name '${site}' (lowercase letters, digits and hyphens, starting with a letter)."
        [[ -z "${host}" ]] || valid_host "${host}" || die "invalid host name '${host}'."
        command -v docker >/dev/null || die "Docker is not installed: run init first."
        ensure_db
        bring_up_site "${site}" "${host}" 0
        ;;
    restore)
        # The platform put the files back (settings, sites, dumps). Start a new MariaDB,
        # re-create each site's database user, import its dump, start the site.
        [[ -f "${SETTINGS}" ]] || die "wordpress: the restored settings are missing."
        command -v docker >/dev/null || die "Docker is not installed: run init first."
        ensure_db
        # Read the whole list first: docker commands in the loop would swallow a piped list.
        restored_sites=()
        while IFS= read -r site; do [[ -z "${site}" ]] || restored_sites+=("${site}"); done < <(list_sites)
        [[ "${#restored_sites[@]}" -gt 0 ]] || die "wordpress: the restored files hold no site."
        for site in "${restored_sites[@]}"; do
            bring_up_site "${site}" "" 1
        done
        ;;
    status)
        [[ -f "${SETTINGS}" ]] || die "wordpress is not installed."
        load_main
        cid="$(db_cid || true)"
        [[ -n "${cid}" && "$(docker inspect --format '{{.State.Health.Status}}' "${cid}")" == healthy ]] || die "MariaDB is not healthy."
        log "wordpress: MariaDB ready"
        n=0
        status_sites=()
        while IFS= read -r site; do [[ -z "${site}" ]] || status_sites+=("${site}"); done < <(list_sites)
        for site in ${status_sites[@]+"${status_sites[@]}"}; do
            WP_HOST=""
            settings_load "${SITES_DIR}/${site}/settings.env" "${SITE_KEYS}"
            scid="$(site_compose "${site}" ps -q wordpress 2>/dev/null || true)"
            health="stopped"
            [[ -z "${scid}" ]] || health="$(docker inspect --format '{{.State.Health.Status}}' "${scid}")"
            [[ "${health}" == healthy ]] || die "site ${site} is ${health}."
            where="no public route"
            [[ -z "${WP_HOST}" ]] || where="https://${WP_HOST}"
            log "  site ${site}: ready · database $(db_name "${site}") · ${where}"
            n=$((n + 1))
        done
        log "  ${n} site(s)"
        ;;
    images)
        load_main
        printf '%s\n' "${MARIADB_IMAGE:-mariadb:11.4}" "${WORDPRESS_IMAGE:-wordpress:6-apache}" "${WORDPRESS_CLI_IMAGE:-wordpress:cli}"
        ;;
    outdated)
        { outdated_images vps-platform-wordpress-db; outdated_images vps-platform-wp-; } | sort -u
        ;;
    update)
        # The images were pulled: bring MariaDB up with its new image, then each site. No data is touched.
        [[ -f "${SETTINGS}" ]] || die "wordpress is not installed."
        load_main
        wp_env
        db_compose up -d --wait >/dev/null
        update_sites=()
        while IFS= read -r site; do [[ -z "${site}" ]] || update_sites+=("${site}"); done < <(list_sites)
        for site in ${update_sites[@]+"${update_sites[@]}"}; do
            site_compose "${site}" up -d --wait >/dev/null
            log "wordpress: ${site}: running with the current images."
        done
        ;;
    remove-plan)
        if [[ -n "${2:-}" ]]; then
            log "  - stop and delete the container of the site '${2}'"
            log "  - delete its database ($(db_name "${2}")) and its database user (the dump is in the final backup)"
            log "  - unpublish its route (wp-${2})"
        else
            log "  - stop and delete every WordPress site: $(list_sites | tr '\n' ' ')and the shared MariaDB"
            log "  - unpublish their routes"
        fi
        ;;
    remove)
        [[ -n "${REMOVED_DIR:-}" ]] || die "wordpress: REMOVED_DIR is missing."
        load_main
        if [[ -n "${2:-}" ]]; then
            remove_site "${2}"
        else
            remove_sites=()
            while IFS= read -r site; do [[ -z "${site}" ]] || remove_sites+=("${site}"); done < <(list_sites)
            for site in ${remove_sites[@]+"${remove_sites[@]}"}; do
                site_compose "${site}" down >/dev/null 2>&1 || true
                caddy_unpublish "wp-${site}" >/dev/null
            done
            db_compose down >/dev/null 2>&1 || true
            docker network rm "${DB_NETWORK}" >/dev/null 2>&1 || true
            mv "${APP_DIR}" "${REMOVED_DIR}/wordpress"
            log "wordpress: removed."
        fi
        ;;
    wp)
        # vps-platform plugin run wordpress wp SITE WP-CLI-ARGS...  (for example: wp blog plugin list)
        site="${2:-}"
        [[ -n "${site}" ]] || die "usage: vps-platform plugin run wordpress wp SITE COMMAND... (for example: wp blog plugin list)"
        valid_site "${site}" || die "invalid site name '${site}'."
        [[ -d "${SITES_DIR}/${site}/html" ]] || die "wordpress: no site named '${site}'."
        shift 2
        [[ $# -gt 0 ]] || die "usage: vps-platform plugin run wordpress wp ${site} COMMAND... (for example: option get siteurl)"
        load_main
        [[ -n "$(db_cid || true)" ]] || die "wordpress: MariaDB is not running."
        # Run as the owner of the site's files, whoever types the command: WP-CLI refuses root.
        WP_RUN_UID="$(stat -c %u "${SITES_DIR}/${site}/html" 2>/dev/null || stat -f %u "${SITES_DIR}/${site}/html")"
        WP_RUN_GID="$(stat -c %g "${SITES_DIR}/${site}/html" 2>/dev/null || stat -f %g "${SITES_DIR}/${site}/html")"
        export WP_RUN_UID WP_RUN_GID
        pull_missing_images "${WORDPRESS_CLI_IMAGE}"
        wp_flags=()
        [[ -t 0 ]] || wp_flags=(-T)
        site_compose "${site}" --profile cli run --rm ${wp_flags[@]+"${wp_flags[@]}"} cli wp "$@"
        ;;
    import)
        # vps-platform plugin run wordpress import SITE DUMP ARCHIVE [--replace]
        shift
        replace=0
        import_args=()
        for a in "$@"; do
            if [[ "${a}" == --replace ]]; then replace=1; else import_args+=("${a}"); fi
        done
        [[ "${#import_args[@]}" -ge 3 ]] || die "usage: vps-platform plugin run wordpress import SITE DUMP.sql[.gz|.bz2|.xz] [MORE-DUMPS...] ARCHIVE.tar[.gz|.bz2|.xz] [--replace]"
        command -v docker >/dev/null || die "Docker is not installed: run init first."
        # SITE, then one or more dumps, then the archive last.
        import_dumps=("${import_args[@]:1:$((${#import_args[@]} - 2))}")
        import_site "${import_args[0]}" "${import_args[$((${#import_args[@]} - 1))]}" "${replace}" "${import_dumps[@]}"
        ;;
    backup-paths)
        printf '%s\n' "${APP_DIR}/settings.env" "${SITES_DIR}" "${APP_DIR}/dumps" "${APP_DIR}/inventory.txt"
        ;;
    prepare-backup)
        # One consistent dump per site, written next to the files. A failure stops this
        # application's backup, so a stale dump is never saved as if it were current.
        [[ -f "${SETTINGS}" ]] || die "wordpress is not installed."
        load_main
        cid="$(db_cid || true)"
        [[ -n "${cid}" ]] || die "MariaDB is not running: cannot dump the sites."
        mkdir -p "${APP_DIR}/dumps"
        inv="$(mktemp "${APP_DIR}/inventory.XXXXXX")"
        {
            printf '# site, public host, database, WordPress version, image\n'
        } >"${inv}"
        version_of() { sed -n "s/^\$wp_version = '\(.*\)';/\1/p" "${SITES_DIR}/$1/html/wp-includes/version.php" 2>/dev/null || true; }
        while IFS= read -r site; do
            [[ -n "${site}" ]] || continue
            db="$(db_name "${site}")"
            out="${APP_DIR}/dumps/${site}"
            (umask 077 && mkdir -p "${out}")
            non_innodb="$(db_root -N -e "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='${db}' AND table_type='BASE TABLE' AND engine <> 'InnoDB'" </dev/null)"
            mode=(--single-transaction)
            [[ "${non_innodb}" == 0 ]] || mode=(--lock-tables)
            (umask 077 && db_root_dump "${mode[@]}" --quick --routines --events --triggers \
                --default-character-set=utf8mb4 "${db}" </dev/null >"${out}/db.sql.tmp")
            [[ -s "${out}/db.sql.tmp" ]] || die "the dump of ${site} is empty."
            mv "${out}/db.sql.tmp" "${out}/db.sql"
            (umask 077 && db_root -N -e "SHOW CREATE USER '${db}'@'%'; SHOW GRANTS FOR '${db}'@'%'" </dev/null | sed 's/$/;/' >"${out}/grants.sql")
            WP_HOST=""
            settings_load "${SITES_DIR}/${site}/settings.env" "${SITE_KEYS}"
            printf 'site=%s host=%s database=%s wordpress=%s image=%s\n' "${site}" "${WP_HOST:--}" "${db}" \
                "$(version_of "${site}")" "${WORDPRESS_IMAGE}" >>"${inv}"
        done < <(list_sites)
        chmod 600 "${inv}"
        mv "${inv}" "${APP_DIR}/inventory.txt"
        ;;
    verify-restore)
        # Import every restored dump into a throwaway MariaDB with no network, then read it back.
        rdir="${RESTORED_APP_DIR}"
        [[ -f "${rdir}/inventory.txt" ]] || die "wordpress: the restored inventory is missing."
        MARIADB_IMAGE="mariadb:11.4"
        settings_load "${rdir}/settings.env" "${KEYS}"
        name="${RESTORE_PROJECT}-mariadb"
        tmp="$(mktemp -d "${RESTORE_DIR:-${TMPDIR:-/tmp}}/wp-verify.XXXXXX")"
        trap 'docker rm -f "${name}" >/dev/null 2>&1 || true; rm -rf "${tmp}"' EXIT
        docker rm -f "${name}" >/dev/null 2>&1 || true
        docker run -d --name "${name}" --network none --user "$(id -u):$(id -g)" \
            -e MARIADB_ALLOW_EMPTY_ROOT_PASSWORD=1 -v "${tmp}:/var/lib/mysql" "${MARIADB_IMAGE}" >/dev/null
        ready=0
        for _ in $(seq 1 60); do
            # The image starts a temporary server to initialize, then the real one: wait for the second.
            if [[ "$(docker logs "${name}" 2>&1 | grep -c 'ready for connections')" -ge 2 ]]; then ready=1; break; fi
            sleep 2
        done
        [[ "${ready}" -eq 1 ]] || die "wordpress: the throwaway MariaDB did not start."
        count=0
        for sdir in "${rdir}/sites"/*/; do
            [[ -d "${sdir}" ]] || continue
            site="$(basename "${sdir}")"
            db="$(db_name "${site}")"
            dump="${rdir}/dumps/${site}/db.sql"
            [[ -s "${dump}" ]] || die "wordpress: ${site}: its database dump is missing from the backup."
            [[ -f "${sdir}/html/wp-config.php" ]] || die "wordpress: ${site}: wp-config.php is missing from the restored files."
            docker exec -i "${name}" mariadb -uroot -e "CREATE DATABASE \`${db}\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci"
            docker exec -i "${name}" mariadb -uroot "${db}" <"${dump}"
            tables="$(docker exec -i "${name}" mariadb -uroot -N -e "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='${db}'")"
            WP_HOST="" WP_TABLE_PREFIX=""
            settings_load "${sdir}/settings.env" "${SITE_KEYS}"
            url="$(docker exec -i "${name}" mariadb -uroot -N -e "SELECT option_value FROM \`${db}\`.\`${WP_TABLE_PREFIX:-wp_}options\` WHERE option_name='siteurl'" 2>/dev/null || true)"
            detail="setup not completed yet"
            [[ -z "${url}" ]] || detail="siteurl ${url}"
            log "       wordpress: ${site}: ${tables} table(s) imported, ${detail}."
            count=$((count + 1))
        done
        [[ "${count}" -gt 0 ]] || die "wordpress: the backup holds no site."
        ;;
    *) printf 'unsupported command\n' >&2; exit 64 ;;
esac
