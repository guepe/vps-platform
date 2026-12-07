#!/usr/bin/env bash
# Settings files: KEY=value lines, owner-only (0600), never `source`d.
# Only the keys a caller allows are read, so a value can never run as code.

settings_valid_key() { [[ "$1" =~ ^[A-Z][A-Z0-9_]*$ ]]; }

# settings_load FILE "KEY1 KEY2 ..."
# Sets each allowed key found in FILE as a shell variable. Unknown keys are
# reported by name only (never by value). Refuses a file others can read.
settings_load() {
    local file="$1" allowed="$2" line key val
    [[ -f "${file}" ]] || return 0
    if [[ -n "$(find "${file}" -maxdepth 0 -perm /077)" ]]; then
        die "settings file ${file} is readable by other users: run chmod 600 on it."
    fi
    while IFS= read -r line || [[ -n "${line}" ]]; do
        case "${line}" in '' | '#'*) continue ;; esac
        [[ "${line}" == *=* ]] || { log "Ignored a line without '=' in ${file}." >&2; continue; }
        key="${line%%=*}"
        val="${line#*=}"
        if settings_valid_key "${key}" && [[ " ${allowed} " == *" ${key} "* ]]; then
            printf -v "${key}" '%s' "${val}"
        else
            log "Ignored unknown key '${key}' in ${file}." >&2
        fi
    done <"${file}"
}

# settings_save FILE KEY...
# Writes the current value of each KEY, 0600, atomically (temp file + rename).
settings_save() {
    local file="$1" tmp key val
    shift
    for key in "$@"; do
        settings_valid_key "${key}" || die "invalid settings key '${key}'."
        val="${!key-}"
        [[ "${val}" != *$'\n'* ]] || die "the value of ${key} contains a line break."
    done
    tmp="$(umask 077 && mktemp "${file}.XXXXXX")"
    chmod 600 "${tmp}"
    for key in "$@"; do
        printf '%s=%s\n' "${key}" "${!key-}" >>"${tmp}"
    done
    mv "${tmp}" "${file}"
}
