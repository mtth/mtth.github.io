#!/usr/bin/env bash
# shellcheck disable=SC2064

set -o errexit
set -o nounset
set -o pipefail

gist_url=https://gist.githubusercontent.com/mtth/79f9e30413a4cb8b1a9fc3fe66cdf5e5
gpg_fingerprint=94EF54462AC4228840C62D985AA4C330351F0BCD

usage() { # [CODE] /
	local name="${0##*/}"
	cat <<-EOF
		Dotfiles installation utility

		This script is useful to set up a development environment. See
		$gist_url
		for more information. Requires curl, tar, and GnuPG.

		Synopsis:
		  $name -I [-p COMMAND] [-d PATH | -- ARG...]
		  $name -V [-p COMMAND] [PATTERN]
		  $name -h

		Commands:
		  -I  Run installer from a temporary directory, ejecting the runtime. Any
		      arguments after -- are forwarded to the installer.
		  -V  View files whose paths match PATTERN. Omit PATTERN to list file names.
		  -h  Show help and exit.

		Options:
		  -d PATH     Extract files to PATH without running the installer. PATH must
		              not exist.
		  -p COMMAND  Acquire passphrase with a trusted COMMAND (via sh -c, after
		              verification) rather than via pinentry. It must print the
		              passphrase on one line. Never include the passphrase in
		              COMMAND.

		Environment:
		  PAGER     Command for viewing matching files. Defaults to less.

		Examples:
		  bash <(curl -fsSL https://mtth.github.io/x/dotfiles.sh) -I # Bash
		  bash (curl -fsSL https://mtth.github.io/x/dotfiles.sh | psub) -I # Fish
	EOF
	exit "${1:-2}"
}

fail() { # MSG [CODE] /
	printf 'error: %s\n' "$1" >&2
	exit "${2:-1}"
}

fail_gpg() { # LOG MSG /
	cat "$1" >&2
	fail "$2"
}

download_and_verify_archive() { # TMPDIR /
	local root="$1"
	local log="$root/gpg.log"
	local gpg_opts=(--no-options --batch --no-autostart --homedir "$root")

	local key_url="https://keys.openpgp.org/vks/v1/by-fingerprint/$gpg_fingerprint"
	curl -q -fsSL "$key_url" -o "$root/signing-key.asc" \
			|| fail 'could not download signing key'
	gpg "${gpg_opts[@]}" --import "$root/signing-key.asc" 2>"$log" \
			|| fail_gpg "$log" 'could not import signing key'
	curl -q -fsSL "$gist_url/raw/dotfiles.tar.gz.gpg.asc" -o "$root/snapshot.asc" \
			|| fail 'could not download snapshot'

	local options
	local verify_opts=()
	options="$(gpg --no-options --dump-options 2>"$log")" \
			|| fail_gpg "$log" 'could not read GnuPG options'
	if grep -Fxq -- --assert-signer <<<"$options"; then
		verify_opts=(--assert-signer "$gpg_fingerprint")
	else
		verify_opts=(--status-fd 3)
	fi
	if ! gpg "${gpg_opts[@]}" "${verify_opts[@]}" --output - \
			--verify <"$root/snapshot.asc" >"$root/encrypted" \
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

decrypt_archive() { # TMPDIR /
	local root="$1" log="$1/gpg.log"
	# Use the caller's agent for pinentry, separate from the verification keyring.
	local opts=(--no-options --no-symkey-cache --status-fd 3 --output -)
	if [[ -n $OPT_passphrase_cmd ]]; then
		sh -c "$OPT_passphrase_cmd" 2>/dev/null |
				gpg "${opts[@]}" --batch --pinentry-mode loopback --passphrase-fd 0 \
						--decrypt "$root/encrypted" >"$root/verified.tar.gz" \
						3>"$root/status" 2>"$log" \
				|| fail_gpg "$log" 'passphrase retrieval or snapshot decryption failed'
	else
		gpg "${opts[@]}" --decrypt "$root/encrypted" >"$root/verified.tar.gz" \
				3>"$root/status" 2>"$log" || fail_gpg "$log" 'snapshot decryption failed'
	fi
	grep -Fxq '[GNUPG:] DECRYPTION_OKAY' "$root/status" \
			|| fail_gpg "$log" 'snapshot decryption failed'
}

install() { # TMPDIR [ARG...] /
	local tmpdir="$1" destination="${OPT_target:-$1/extracted}"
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
		"$destination/install.sh" -e "$@"
	fi
}

view() ( # TMPDIR PATTERN /
	local root="$1" pattern="$2" path matches=()
	cd -- "$root"
	mkdir extracted
	tar -xzf verified.tar.gz -C extracted
	cd ./extracted

	find . -type f -print0 >../names
	while IFS= read -r -d '' path; do
		# shellcheck disable=SC2319 # =~ returns 2 for an invalid regex.
		if [[ -z $pattern ]]; then
			printf '%s\n' "${path#./}"
		elif [[ ${path#./} =~ $pattern ]]; then
			matches+=("$path")
		elif (( $? == 2 )); then
			fail 'invalid pattern'
		fi
	done <../names
	[[ -n $pattern ]] || return 0
	(( ${#matches[@]} )) || fail 'no matching files'
	sh -c "${PAGER:-less}"' "$@"' sh "${matches[@]}"
)

main() { # ... /
	local cmd='' OPT_passphrase_cmd='' OPT_target='' opt
	while getopts :IVd:hp: opt "$@"; do
		case "$opt" in
			I) cmd=INSTALL ;;
			V) cmd=VIEW ;;
			d)
				[[ -n $OPTARG ]] || fail 'empty target directory' 2
				OPT_target="$OPTARG"
				;;
			p)
				[[ $OPTARG == *[![:space:]]* ]] || fail 'empty passphrase command' 2
				OPT_passphrase_cmd="$OPTARG"
				;;
			h) usage 0 ;;
			:) fail "missing value for -$OPTARG" 2 ;;
			\?) fail "unknown option: -$OPTARG" 2 ;;
			*) fail "unhandled option: -$opt" ;;
		esac
	done
	shift $(( OPTIND-1 ))
	[[ -n $cmd ]] || usage 2

	case "$cmd" in
		INSTALL)
			if [[ -n $OPT_target ]]; then
				(( $# == 0 )) || fail '-d takes no installer arguments' 2
				[[ ! -e $OPT_target && ! -L $OPT_target ]] \
						|| fail "already exists: $OPT_target"
			fi
			;;
		VIEW)
			(( $# <= 1 )) || fail 'expected 0 or 1 arguments' 2
			;;
		*) fail 'unexpected command' ;;
	esac

	local tmpdir
	tmpdir="$(mktemp -d -- "${TMPDIR:-/tmp}/dotfiles.XXXXXX")"
	[[ $tmpdir == /* ]] || tmpdir="$PWD/$tmpdir"
	trap "rm -rf -- $(printf %q "$tmpdir")" EXIT
	download_and_verify_archive "$tmpdir"
	decrypt_archive "$tmpdir"
	case "$cmd" in
		INSTALL) install "$tmpdir" "$@" ;;
		VIEW) view "$tmpdir" "${1:-}" ;;
	esac
}

main "$@"
