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

		This script is useful to set up a development environment. See
		$gist_url
		for more information.

		Synopsis:
		  $name -I [-d PATH | -- ARG...]
		  $name -V [-p PAGER] [PATTERN]
		  $name -h

		Commands:
		  -I  Run installer from a temporary directory, ejecting the runtime. Any
		      arguments after -- are forwarded to the installer.
		  -V  View files whose paths match PATTERN. Omit PATTERN to list file names.
		  -h  Show help and exit.

		Options:
		  -d PATH   Extract files to PATH without running the installer. PATH must
		            not exist.
		  -p PAGER  Pager to use for viewing files. Defaults to $default_pager.

		Examples:
		  bash <(curl -fsSL https://mtth.github.io/x/dotfiles.sh) -I # Bash
		  bash (curl -fsSL https://mtth.github.io/x/dotfiles.sh | psub) -I # Fish
	EOF
	exit "${1:-2}"
}

main() { # ... /
	local \
			cmd='' \
			OPT_pager="$default_pager" \
			OPT_target='' \
			opt tmpdir next=1
	while getopts :IVd:hp: opt "$@"; do
		case "$opt" in
			I) cmd=INSTALL ;;
			V) cmd=VIEW ;;
			d)
				[[ -n $OPTARG ]] || fail 'empty target directory' 2
				OPT_target="$OPTARG"
				;;
			h) usage 0 ;;
			p) OPT_pager="$OPTARG" ;;
			:) fail "missing value for -$OPTARG" 2 ;;
			\?) fail "unknown option: -$OPTARG" 2 ;;
			*) fail "unhandled option: -$opt" ;;
		esac
		next=$OPTIND
	done
	shift $(( OPTIND-1 ))
	[[ -n $cmd ]] || usage 2

	case "$cmd" in
		INSTALL)
			# getopts consumes -- when it stops parsing options.
			(( $# == 0 || OPTIND > next )) || fail 'use -- before installer arguments' 2
			if [[ -n $OPT_target ]]; then
				(( $# == 0 )) || fail '-d takes no installer arguments' 2
				[[ ! -e $OPT_target && ! -L $OPT_target ]] || fail "already exists: $OPT_target"
			fi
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
		INSTALL) install "$tmpdir" "$@" ;;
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

install() { # TMPDIR [ARG...] /
	local tmpdir="$1" destination="${OPT_target:-$1/dotfiles}"
	shift
	if [[ -n $OPT_target ]]; then
		mkdir -p -- "$(dirname -- "$destination")"
	fi
	mkdir -- "$destination" || fail "could not create $destination"
	if ! tar -xzf "$tmpdir/verified.tar.gz" -C "$destination" \
			|| [[ ! -x $destination/install.sh ]]; then
		rm -rf -- "$destination"
		fail 'could not extract dotfiles snapshot'
	fi
	if [[ -n $OPT_target ]]; then
		printf 'dotfiles imported to %s\n' "$destination"
	else
		# A linked runtime would break when the temporary snapshot is removed.
		"$destination/install.sh" -e "$@"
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
		mkdir dotfiles
		tar -xzf verified.tar.gz -C dotfiles -T names.txt
		find dotfiles -type f -print0 | xargs -0 "$OPT_pager"
	fi
)

main "$@"
