#!/usr/bin/env bash

set -o errexit
set -o nounset
set -o pipefail
gist_url=https://gist.githubusercontent.com/mtth/79f9e30413a4cb8b1a9fc3fe66cdf5e5
gpg_fingerprint=94EF54462AC4228840C62D985AA4C330351F0BCD

default_pager=less

usage() { # [CODE] /
	local name="${0##*/}"
	cat <<-EOF
		Dotfiles installation utility

		This script is useful to set up a temporary development environment. See
		$gist_url for
		more information.

		Synopsis:
		  $name -I [-m] [-d PATH]
		  $name -V [-p PAGER] [PATTERN]
		  $name -h

		Commands:
		  -I  Install dotfiles.
		  -V  View the files matching PATTERN within the dotfiles/ folder. If
		      PATTERN is omitted, the list of file names is displayed.
		  -h  Show help and exit.

		Options:
		  -d PATH   Directory path used to store dotfiles/. Defaults to
		            \$HOME/.local/opt.
		  -m        Manual mode, do not invoke the installation script.
		  -p PAGER  Pager to use for viewing files. Defaults to $default_pager.

		Examples:
		  bash <(curl -fsSL https://mtth.github.io/x/dotfiles.sh) -I
	EOF
	exit "${1:-2}"
}

main() { # ... /
	local \
			cmd='' \
			OPT_pager="$default_pager" OPT_run_install=1 \
			OPT_workdir="$HOME/.local/opt" \
			opt tmpdir
	while getopts :IVd:hmp: opt "$@"; do
		case "$opt" in
			I) cmd=INSTALL ;;
			V) cmd=VIEW ;;
			d) OPT_workdir="$OPTARG" ;;
			h) usage 0 ;;
			m) OPT_run_install=0 ;;
			p) OPT_pager="$OPTARG" ;;
			:) fail "missing value for -$OPTARG" 2 ;;
			\?) fail "unknown option: -$OPTARG" 2 ;;
			*) fail "unhandled option: -$opt" ;;
		esac
	done
	shift $(( OPTIND-1 ))
	[[ -n $cmd ]] || usage 2

	case "$cmd" in
		INSTALL)
			(( $# == 0 )) || fail 'expected 0 arguments' 2
			check_destination "$OPT_workdir/dotfiles"
			;;
		VIEW)
			(( $# <= 1 )) || fail 'expected 0 or 1 arguments' 2
			;;
		*) fail 'unexpected command' ;;
	esac
	tmpdir="$(mktemp -d -- "${TMPDIR:-/tmp}/dotfiles.XXXXXX")"
	[[ $tmpdir == /* ]] || tmpdir="$PWD/$tmpdir"
	# Save the quoted path before the local variable goes out of scope.
	# shellcheck disable=SC2064
	trap "$(printf 'rm -rf -- %q' "$tmpdir")" EXIT
	verify_snapshot "$tmpdir"

	case "$cmd" in
		INSTALL) install "$tmpdir/verified.tar.gz" ;;
		VIEW) view "$tmpdir" "${1:-}" ;;
	esac
}

fail() { # MSG [CODE] /
	printf 'error: %s\n' "$1" >&2
	exit "${2:-1}"
}

fail_gpg() { # LOG MSG /
	cat "$1" >&2
	fail "$2"
}

verify_snapshot() { # TMPDIR /
	local root="$1" key_url options
	local log="$root/gpg.log"
	local gpg_opts=(--no-options --batch --no-autostart --homedir "$root")
	local verify_opts=()
	key_url="https://keys.openpgp.org/vks/v1/by-fingerprint/$gpg_fingerprint"
	curl -q -fsSL "$key_url" -o "$root/signing-key.asc" \
			|| fail 'could not download signing key'
	gpg "${gpg_opts[@]}" --import "$root/signing-key.asc" 2>"$log" \
			|| fail_gpg "$log" 'could not import signing key'
	curl -q -fsSL "$gist_url/raw/dotfiles.tar.gz.asc" -o "$root/snapshot.asc" \
			|| fail 'could not download snapshot'

	options="$(gpg --no-options --dump-options 2>"$log")" \
			|| fail_gpg "$log" 'could not read GnuPG options'
	if grep -Fxq -- --assert-signer <<<"$options"; then
		verify_opts=(--assert-signer "$gpg_fingerprint")
	else
		verify_opts=(--status-fd 3)
	fi
	if ! gpg "${gpg_opts[@]}" "${verify_opts[@]}" --output - \
			--verify "$root/snapshot.asc" >"$root/verified.tar.gz" \
			3>"$root/status" 2>"$log"; then
		fail_gpg "$log" 'snapshot signature verification failed'
	fi
	if [[ ${verify_opts[0]} == --status-fd ]]; then
		# VALIDSIG reports the primary fingerprint after the signature fields.
		# It can also accompany a cryptographically valid but unusable signature.
		awk -v fingerprint="$gpg_fingerprint" '
			$1 != "[GNUPG:]" { next }
			$2 == "VALIDSIG" && $12 == fingerprint { matched = 1 }
			$2 ~ /^(BADSIG|ERRSIG|EXPSIG|EXPKEYSIG|REVKEYSIG)$/ { invalid = 1 }
			END { exit (!matched || invalid) }
		' "$root/status" || fail_gpg "$log" 'snapshot signature verification failed'
	fi
}

check_destination() { # PATH /
	[[ ! -e $1 && ! -L $1 ]] || fail "already exists: $1"
}

install() { # ARCHIVE /
	local archive="$1" destination="$OPT_workdir/dotfiles"
	mkdir -p -- "$OPT_workdir"
	mkdir -- "$destination" || fail "could not create $destination"
	if ! tar -xzf "$archive" -C "$destination" --strip-components 1 dotfiles \
			|| [[ ! -x $destination/install.sh ]]; then
		rm -rf -- "$destination"
		fail 'could not extract dotfiles snapshot'
	fi
	printf 'dotfiles imported to %s\n' "$destination"

	if (( OPT_run_install )); then
		(
			CDPATH='' cd -- "$OPT_workdir"
			dotfiles/install.sh
		)
	fi
}

view() ( # TMPDIR PATTERN /
	local root="$1" pattern="$2"
	cd -- "$root"

	if [[ -z $pattern ]]; then
		tar -tzf verified.tar.gz | grep -Ev '/$'
	else
		tar -tzf verified.tar.gz | grep -E -e "$pattern" | grep -Ev '/$' >names.txt \
			|| fail 'no matching files'
		tar -xzf verified.tar.gz -T names.txt
		find dotfiles -type f -print0 | xargs -0 "$OPT_pager"
	fi
)

main "$@"
