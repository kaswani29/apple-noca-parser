#!/usr/bin/env bash
set -euo pipefail

usage() {
    cat <<'EOF'
Usage: install_launchagent.sh [options]

  --host HOST               Listen address (default: 127.0.0.1)
  --port PORT               TCP port (default: 8095)
  --ocr-level accurate|fast  Vision text recognition level (default: accurate)
  --som-format png|jpeg     Set-of-Mark image format (default: png)
  --max-elements N          Positive element limit (default: 128)
  --enable-fm-guard         Enable Foundation Models risk assessment
  --binary PATH             Executable (default: repo's .build/release/apple-noca-parser)
  --label LABEL             LaunchAgent label (default: com.kaswani29.apple-noca-parser)
  --plist-out PATH          Plist path (default: $HOME/Library/LaunchAgents/$LABEL.plist)
  --log-dir PATH            Log directory (default: $HOME/Library/Logs/apple-noca-parser)
  --dry-run                 Print the plist to stdout
  --uninstall               Unload the agent and remove its plist
  -h, --help                Show this help
EOF
}

die() {
    printf 'install_launchagent.sh: %s\n' "$*" >&2
    exit 1
}

positive_integer() {
    local flag=$1 value=$2 limit=$3 LC_ALL=C
    [[ $value != *[!0-9]* ]] || die "$flag requires an integer from 1 to $limit"
    # Strip leading zeroes and compare as strings to avoid octal parsing and overflow.
    value=${value#"${value%%[!0]*}"}
    if [[ -z $value || ${#value} -gt ${#limit} ||
          ( ${#value} -eq ${#limit} && $value > $limit ) ]]; then
        die "$flag requires an integer from 1 to $limit"
    fi
    printf '%s\n' "$value"
}

absolute_path() {
    local flag=$1 path=$2
    [[ $path = /* ]] || path=$PWD/$path
    # Reject invalid UTF-8 and path characters that XML cannot safely round-trip.
    /usr/bin/perl -MEncode -e '
        my $path = decode("UTF-8", $ARGV[0], Encode::FB_CROAK);
        exit($path =~ /[\x00-\x1F\x{FFFE}\x{FFFF}]/ ? 1 : 0);
    ' -- "$path" 2>/dev/null || die "$flag requires a UTF-8 path without control characters"
    printf '%s\n' "$path"
}

plist_string() {
    local indent=$1 value=$2
    value=${value//&/"&amp;"}
    value=${value//</"&lt;"}
    value=${value//>/"&gt;"}
    value=${value//\"/"&quot;"}
    value=${value//\'/"&apos;"}
    printf '%s<string>%s</string>\n' "$indent" "$value"
}

write_plist() {
    cat <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
EOF
    plist_string '  ' "$label"
    printf '  <key>ProgramArguments</key>\n  <array>\n'
    local arg
    for arg in "$@"; do
        plist_string '    ' "$arg"
    done
    cat <<'EOF'
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>StandardOutPath</key>
EOF
    plist_string '  ' "${log_dir%/}/stdout.log"
    printf '  <key>StandardErrorPath</key>\n'
    plist_string '  ' "${log_dir%/}/stderr.log"
    cat <<'EOF'
  <key>ProcessType</key>
  <string>Background</string>
</dict>
</plist>
EOF
}

bootout_agent() {
    local target=$1 output status print_status=0
    if output=$(launchctl bootout "$target" 2>&1); then
        return 0
    else
        status=$?
    fi
    case $status in
        3|113) return 0 ;; # No such process or service.
    esac
    # launchctl can report a generic bootout error for an absent service.
    launchctl print "$target" >/dev/null 2>&1 || print_status=$?
    [[ $print_status -eq 113 ]] || die "could not unload $target: $output"
}

host=127.0.0.1
port=8095
ocr_level=accurate
som_format=png
max_elements=128
enable_fm_guard=false
binary=
label=com.kaswani29.apple-noca-parser
plist_path=
log_dir=
dry_run=false
uninstall=false

while [[ $# -gt 0 ]]; do
    case $1 in
        --host|--port|--ocr-level|--som-format|--max-elements|--binary|--label|--plist-out|--log-dir)
            [[ $# -ge 2 && -n $2 && $2 != --* && $2 != -h ]] || die "$1 requires a value"
            case $1 in
                --host) host=$2 ;;
                --port) port=$2 ;;
                --ocr-level) ocr_level=$2 ;;
                --som-format) som_format=$2 ;;
                --max-elements) max_elements=$2 ;;
                --binary) binary=$2 ;;
                --label) label=$2 ;;
                --plist-out) plist_path=$2 ;;
                --log-dir) log_dir=$2 ;;
            esac
            shift
            ;;
        --enable-fm-guard) enable_fm_guard=true ;;
        --dry-run) dry_run=true ;;
        --uninstall) uninstall=true ;;
        -h|--help) usage; exit 0 ;;
        *) die "unknown option: $1 (see --help)" ;;
    esac
    shift
done

[[ $label =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] ||
    die "--label must start with a letter or digit and contain only letters, digits, dots, underscores, or hyphens"
plist_path=$(absolute_path --plist-out "${plist_path:-$HOME/Library/LaunchAgents/$label.plist}")

if ! "$dry_run"; then
    [[ ! -L $plist_path ]] || die "refusing to use a symlink as the plist: $plist_path"
    if [[ -e $plist_path ]]; then
        [[ -f $plist_path ]] &&
            [[ $(plutil -extract Label raw -expect string -o - "$plist_path" 2>/dev/null) == "$label" ]] ||
            die "existing file is not a plist for $label: $plist_path"
    fi
    domain="gui/$(id -u)"
fi

if "$uninstall"; then
    ! "$dry_run" || die "--dry-run and --uninstall cannot be used together"
    bootout_agent "$domain/$label"
    rm -f -- "$plist_path"
    printf 'Uninstalled %s\n' "$label"
    exit 0
fi

/usr/bin/perl -MSocket=AF_INET,AF_INET6,inet_pton -e '
    my ($address, $scope) = $ARGV[0] =~ /\A([^%]+)(?:%([A-Za-z0-9._-]+))?\z/;
    exit !(defined $address &&
           (inet_pton(AF_INET6, $address) || (!defined $scope && inet_pton(AF_INET, $address))));
' -- "$host" || die "--host requires an IPv4 or IPv6 address"
port=$(positive_integer --port "$port" 65535)
max_elements=$(positive_integer --max-elements "$max_elements" 9223372036854775807)
[[ $ocr_level = accurate || $ocr_level = fast ]] || die "--ocr-level requires accurate or fast"
[[ $som_format = png || $som_format = jpeg ]] || die "--som-format requires png or jpeg"

if [[ -z $binary ]]; then
    repo_root=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
    binary=$repo_root/.build/release/apple-noca-parser
fi
binary=$(absolute_path --binary "$binary")
log_dir=$(absolute_path --log-dir "${log_dir:-$HOME/Library/Logs/apple-noca-parser}")
program_args=("$binary" --host "$host" --port "$port" --ocr-level "$ocr_level"
    --som-format "$som_format" --max-elements "$max_elements")
if "$enable_fm_guard"; then
    program_args+=(--enable-fm-guard)
fi

if "$dry_run"; then
    write_plist "${program_args[@]}"
    exit 0
fi

[[ -f $binary && -x $binary ]] ||
    die "binary is missing or not executable: $binary (run 'swift build -c release' or pass --binary)"
plist_dir=$(dirname -- "$plist_path")
mkdir -p -- "$plist_dir" "$log_dir"
staged_plist=$(mktemp "$plist_dir/.$label.XXXXXX")
trap 'rm -f -- "$staged_plist"' EXIT
write_plist "${program_args[@]}" > "$staged_plist"
plutil -lint "$staged_plist"
mv -f -- "$staged_plist" "$plist_path"
trap - EXIT

bootout_agent "$domain/$label"
launchctl bootstrap "$domain" "$plist_path"
printf 'Installed %s at %s\n' "$label" "$plist_path"
