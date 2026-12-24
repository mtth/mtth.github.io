#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
	root="$(cd -- "$BATS_TEST_TMPDIR" && pwd -P)"
	script="$BATS_TEST_DIRNAME/../../x/dotfiles.sh"
	TEST_TAR="$(command -v tar)"
	export TEST_ROOT="$root" TEST_TAR
	export TEST_FINGERPRINT=94EF54462AC4228840C62D985AA4C330351F0BCD
	export TEST_MODE=modern TEST_FAILURE=none PAGER=pager
	export TEST_TMPDIR="$root/tmp' space"
	mkdir -p "$root/bin" "$root/fixture/resources" "$TEST_TMPDIR"

	cat >"$root/bin/fake" <<-'FAKE'
	#!/usr/bin/env bash
	set -eu
	command=${0##*/}
	printf '%s\n' "$command" >>"$TEST_ROOT/calls"
	case "$command" in
		curl)
			[[ $# == 5 && $1 == -q && $2 == -fsSL && $4 == -o ]]
			case "$3" in
				https://keys.openpgp.org/vks/v1/by-fingerprint/"$TEST_FINGERPRINT")
					[[ $TEST_FAILURE != key-download ]]
					cp "$TEST_ROOT/signing-key.asc" "$5" ;;
				https://gist.githubusercontent.com/mtth/79f9e30413a4cb8b1a9fc3fe66cdf5e5/raw/dotfiles.tar.gz.gpg.asc)
					[[ $TEST_FAILURE != snapshot-download ]]
					cp "$TEST_ROOT/snapshot.asc" "$5" ;;
				*) exit 99 ;;
			esac
			;;
		secret)
			echo fixture-passphrase >&2
			[[ $TEST_FAILURE != empty ]] || exit 0
			echo fixture-passphrase
			[[ $TEST_FAILURE != retrieval ]]
			;;
		gpg)
			if [[ $2 == --no-symkey-cache ]]; then
				[[ $1 == --no-options && $3 == --status-fd && $4 == 3 ]]
				[[ $5 == --output && $6 == - ]]
				shift 6
				echo 'gpg: decrypt' >&2
				echo decrypt >>"$TEST_ROOT/calls"
				if [[ $1 == --batch ]]; then
					[[ $2 == --pinentry-mode && $3 == loopback ]]
					[[ $4 == --passphrase-fd && $5 == 0 ]]
					shift 5
					IFS= read -r secret
					[[ $secret == fixture-passphrase ]]
				else
					echo pinentry >>"$TEST_ROOT/calls"
				fi
				[[ $1 == --decrypt && $(<"$2") == encrypted ]]
				cat "$TEST_ROOT/archive.tar.gz"
				[[ $TEST_FAILURE != no-status ]] || exit 0
				echo '[GNUPG:] DECRYPTION_OKAY' >&3
				[[ $TEST_FAILURE != decrypt ]]
				exit
			fi
			if [[ $* == '--no-options --dump-options' ]]; then
				echo 'gpg: options' >&2
				[[ $TEST_FAILURE != options ]]
				if [[ $TEST_MODE == modern ]]; then
					printf '%s\n' --assert-signer
				fi
				exit 0
			fi
			[[ $1 == --no-options && $2 == --batch && $3 == --no-autostart ]]
			[[ $4 == --homedir && $5 == "$TMPDIR"/dotfiles.* ]]
			shift 5
			if [[ $1 == --import ]]; then
				echo 'gpg: import' >&2
				[[ $TEST_FAILURE != key-import ]]
				exit
			fi
			echo 'gpg: verify' >&2
			printf '%s\n' verify >>"$TEST_ROOT/calls"
			echo encrypted
			if [[ $TEST_MODE == modern ]]; then
				[[ $1 == --assert-signer && $2 == "$TEST_FINGERPRINT" ]]
			else
				[[ $1 == --status-fd && $2 == 3 ]]
				primary="$TEST_FINGERPRINT"
				[[ $TEST_FAILURE != wrong-key ]] || primary="0123456789ABCDEF${primary:16}"
				if [[ $TEST_FAILURE != unsigned ]]; then
					printf '[GNUPG:] VALIDSIG %s 2026-01-01 1 0 4 0 1 10 00 %s\n' \
							"$TEST_FINGERPRINT" "$primary" >&3
				fi
				case "$TEST_FAILURE" in
					BADSIG|ERRSIG|EXPSIG|EXPKEYSIG|REVKEYSIG)
						printf '[GNUPG:] %s fixture\n' "$TEST_FAILURE" >&3 ;;
				esac
			fi
			[[ $3 == --output && $4 == - && $5 == --verify ]]
			[[ $TEST_FAILURE != bad-signature ]]
			printf '%s\n' verified >>"$TEST_ROOT/calls"
			;;
		tar) exec "$TEST_TAR" "$@" ;;
		pager|less) exec cat "$@" ;;
	esac
	FAKE
	chmod +x "$root/bin/fake"
	for name in curl gpg tar pager less secret; do
		ln -s fake "$root/bin/$name"
	done
	cat >"$root/fixture/install.sh" <<-'FIXTURE'
	#!/usr/bin/env bash
	if env | grep -Fq fixture-passphrase; then exit 1; fi
	printf '%s\n' install >>"$TEST_ROOT/calls"
	printf '%s\n' "$0" >"$TEST_ROOT/installer"
	pwd -P >"$TEST_ROOT/cwd"
	printf '<%s>\n' "$@" >"$TEST_ROOT/args"
	[[ $TEST_FAILURE != install ]]
	FIXTURE
	chmod +x "$root/fixture/install.sh"
	printf 'brew contents\n' >"$root/fixture/resources/Brewfile"
	printf 'fixture contents\n' >"$root/fixture/resources/example file"
	"$TEST_TAR" -czf "$root/archive.tar.gz" -C "$root/fixture" install.sh resources
	: >"$root/signing-key.asc"
	: >"$root/snapshot.asc"
}

teardown() {
	if [[ -d $root/signer ]]; then
		gpgconf --homedir "$root/home" --kill gpg-agent
		gpgconf --homedir "$root/signer" --kill gpg-agent
	fi
	[[ -z $(ls -A -- "$TEST_TMPDIR") ]]
}

dotfiles() { # ... /
	: >"$root/calls"
	HOME="$root/home" PATH="$root/bin:$PATH" TMPDIR="$TEST_TMPDIR" bash "$script" "$@"
}

assert_no_secret_calls() { # /
	if grep -Ex 'secret|decrypt|pinentry' "$root/calls"; then
		return 1
	fi
}

assert_no_payload_calls() { # /
	if grep -Ex 'tar|pager|less|install' "$root/calls"; then
		printf 'used an unverified snapshot\n' >&2
		return 1
	fi
}

@test "offline: -d extracts only after verification and skips installation" {
	run -0 dotfiles -I -d "$root/manual"
	test -x "$root/manual/install.sh"
	cmp "$root/fixture/resources/Brewfile" "$root/manual/resources/Brewfile"
	[[ $(tail -n 3 "$root/calls") == $'decrypt\npinentry\ntar' ]]
}

@test "offline: default installation is standalone and repeatable" {
	local target="$root/home/.local/opt/dotfiles"
	mkdir -p "$target"
	touch "$target/keep"
	for _ in 1 2; do
		run -0 dotfiles -I
		grep -qx install "$root/calls"
		[[ $(<"$root/args") == '<-e>' ]]
		[[ $(<"$root/installer") == "$TEST_TMPDIR"/dotfiles.*/extracted/install.sh ]]
		[[ -z $(ls -A -- "$TEST_TMPDIR") ]]
		test -f "$target/keep"
	done
}

@test "offline: default installation cleans up on installer failure" {
	TEST_FAILURE=install
	run -1 dotfiles -I
	grep -qx install "$root/calls"
}

@test "offline: -d creates a nested relative destination" {
	cd "$root"
	run -0 dotfiles -I -d 'nested/snapshot dir'
	test -x 'nested/snapshot dir/install.sh'
	test ! -e "$root/installer"
}

@test "offline: forwards installer arguments after --" {
	cd "$root"
	run -0 dotfiles -I -- -d -ff -s 'a b'
	[[ $(<"$root/args") == $'<-e>\n<-d>\n<-ff>\n<-s>\n<a b>' ]]
	[[ $(<"$root/cwd") == "$root" ]]
	for operation in -C -R; do
		run -0 dotfiles -I -- "$operation"
		[[ $(<"$root/args") == $'<-e>\n'"<$operation>" ]]
	done
}

@test "offline: leaves bare arguments for the installer to validate" {
	run -0 dotfiles -I unexpected
	[[ $(<"$root/args") == $'<-e>\n<unexpected>' ]]
}

@test "offline: rejects invalid install arguments before downloading" {
	run -2 dotfiles -I -m
	test ! -s "$root/calls"
	run -2 dotfiles -I -d "$root/manual" -- -f
	test ! -s "$root/calls"
	run -2 dotfiles -I -d ''
	test ! -s "$root/calls"
}

@test "offline: lists files with modern and legacy GnuPG" {
	for TEST_MODE in modern legacy; do
		run -0 dotfiles -V
		[[ $output != *'gpg:'* ]]
		grep -Fxq 'resources/Brewfile' <<<"$output"
	done
}

@test "offline: shows diagnostics only from the failed GnuPG step" {
	TEST_FAILURE=key-import
	run ! dotfiles -V
	[[ $output == $'gpg: import\nerror: could not import signing key' ]]
	TEST_FAILURE=options
	run ! dotfiles -V
	[[ $output == $'gpg: options\nerror: could not read GnuPG options' ]]
	for TEST_MODE in modern legacy; do
		TEST_FAILURE=bad-signature
		run ! dotfiles -V
		[[ $output == $'gpg: verify\nerror: snapshot signature verification failed' ]]
	done
}

@test "offline: pages only the requested archive path" {
	run -0 dotfiles -V resources/Brewfile
	[[ $output == 'brew contents' ]]
	run -0 dotfiles -V '^resources/example file$'
	[[ $output == 'fixture contents' ]]
}

@test "offline: honors PAGER arguments and keeps paths with spaces intact" {
	PAGER='pager -n' run -0 dotfiles -V '^resources/example file$'
	[[ $output == $'     1\tfixture contents' ]]
}

@test "offline: defaults to less when PAGER is unset or empty" {
	unset PAGER
	run -0 dotfiles -V example
	grep -qx less "$root/calls"
	PAGER='' run -0 dotfiles -V example
	grep -qx less "$root/calls"
}

@test "offline: rejects empty or missing passphrase commands before downloading" {
	run -2 dotfiles -V -p '' example
	test ! -s "$root/calls"
	run -2 dotfiles -I -p '  '
	test ! -s "$root/calls"
	run -2 dotfiles -I -p
	test ! -s "$root/calls"
}

@test "offline: pages all matching files" {
	run -0 dotfiles -V '^resources/'
	[[ $(sort <<<"$output") == $'brew contents\nfixture contents' ]]
}

@test "offline: rejects an unmatched pattern" {
	run ! dotfiles -V no-such-file
	[[ $output == *'no matching files'* ]]
}

@test "offline: rejects an existing directory before downloading" {
	mkdir -p "$root/manual"
	run ! dotfiles -I -d "$root/manual"
	test ! -s "$root/calls"
}

@test "offline: preserves a dangling symlink and skips downloads" {
	ln -s missing "$root/symlink"
	run ! dotfiles -I -d "$root/symlink"
	test -L "$root/symlink"
	test ! -s "$root/calls"
}

@test "offline: refuses to install or view unverified snapshots" {
	for TEST_MODE in modern legacy; do
		for TEST_FAILURE in key-download key-import snapshot-download bad-signature; do
			printf '%s %s\n' "$TEST_MODE" "$TEST_FAILURE"
			run ! dotfiles -I -p secret -d "$root/rejected"
			assert_no_secret_calls
			assert_no_payload_calls
			test ! -e "$root/rejected"
			run ! dotfiles -V example
			assert_no_secret_calls
			assert_no_payload_calls
			if [[ $TEST_FAILURE == bad-signature ]]; then
				[[ $(grep -cx verify "$root/calls") == 1 ]]
			fi
		done
	done
}

@test "offline: rejects missing, mismatched or invalid legacy signatures" {
	TEST_MODE=legacy
	for TEST_FAILURE in wrong-key unsigned BADSIG ERRSIG EXPSIG EXPKEYSIG REVKEYSIG; do
		printf '%s\n' "$TEST_FAILURE"
		run ! dotfiles -V -p secret example
		assert_no_secret_calls
		[[ $output == $'gpg: verify\nerror: snapshot signature verification failed' ]]
		assert_no_payload_calls
	done
}

@test "offline: removes a failed extraction" {
	printf 'not a tar archive\n' >"$root/archive.tar.gz"
	run ! dotfiles -I -d "$root/bad-archive"
	test ! -e "$root/bad-archive"
}

@test "offline: retrieves once after verification for installation, extraction and viewing" {
	for mode in install extract view; do
		case "$mode" in
			install)
				run -0 dotfiles -I -p secret -- -ff 'a b'
				[[ $(<"$root/args") == $'<-e>\n<-ff>\n<a b>' ]] ;;
			extract)
				run -0 dotfiles -I -p secret -d "$root/manual"
				test -x "$root/manual/install.sh" ;;
			view)
				run -0 dotfiles -V -p secret example
				[[ $output == 'fixture contents' ]] ;;
		esac
		[[ $output != *fixture-passphrase* ]]
		[[ $(grep -Ex 'verified|secret|pinentry|tar' "$root/calls") == $'verified\nsecret\ntar' ]]
	done
}

@test "offline: rejects failed retrieval or incomplete decryption even with readable output" {
	for TEST_FAILURE in empty retrieval no-status decrypt; do
		run ! dotfiles -I -p secret -d "$root/manual"
		[[ $output != *fixture-passphrase* ]]
		[[ $(grep -Ex 'secret|pinentry' "$root/calls") == secret ]]
		assert_no_payload_calls
		test ! -e "$root/manual"
	done
	run ! dotfiles -V
	[[ $output == $'gpg: decrypt\nerror: snapshot decryption failed' ]]
	assert_no_payload_calls
}

@test "real GnuPG verifies the pinned signer before pinentry or scripted retrieval" {
	local fingerprint original="$script" pinned="$TEST_FINGERPRINT"
	local sign=(gpg --no-options --batch --homedir "$root/signer"
			--pinentry-mode loopback --passphrase '')
	mkdir -m 700 "$root/signer" "$root/home"
	export GNUPGHOME="$root/home"
	printf 'pinentry-program %s/bin/pinentry\n' "$root" >"$GNUPGHOME/gpg-agent.conf"
	cat >"$root/bin/pinentry" <<-'PINENTRY'
	#!/bin/bash
	echo OK
	while read -r command _; do
		case "$command" in
			GETPIN)
				touch "$HOME/prompted"
				[[ ! -e $HOME/cancel ]] || { echo 'ERR 83886179 canceled'; exit; }
				echo 'D fixture-passphrase' ;;
			BYE) exit ;;
		esac
		echo OK
	done
	PINENTRY
	chmod +x "$root/bin/pinentry"
	"${sign[@]}" --quick-generate-key 'Snapshot test' ed25519 cert 0 3>&-
	fingerprint="$("${sign[@]}" --with-colons --list-keys |
			awk -F: '$1 == "fpr" { print $10 }')"
	"${sign[@]}" --quick-add-key "$fingerprint" ed25519 sign 0
	"${sign[@]}" --quick-generate-key 'Other signer' ed25519 sign 0
	"${sign[@]}" --armor --export >"$root/signing-key.asc"
	echo fixture-passphrase | gpg --no-options --batch --homedir "$root/signer" \
			--pinentry-mode loopback --passphrase-fd 0 --no-symkey-cache \
			--output "$root/encrypted" --symmetric "$root/archive.tar.gz"
	"${sign[@]}" --local-user "$fingerprint" --armor --output "$root/valid" --sign "$root/encrypted"
	"${sign[@]}" --local-user 'Other signer' --armor --output "$root/wrong" --sign "$root/encrypted"
	sed '3s/^....//' "$root/valid" >"$root/tampered"

	rm -- "$root/bin/gpg"
	script="$root/dotfiles.sh"
	sed "s/^gpg_fingerprint=$pinned$/gpg_fingerprint=$fingerprint/" \
			"$original" >"$script"
	TEST_FINGERPRINT="$fingerprint"
	for archive in encrypted wrong tampered; do
		cp "$root/$archive" "$root/snapshot.asc"
		run ! dotfiles -V -p secret
		[[ $output == *'snapshot signature verification failed'* ]]
		assert_no_secret_calls
		assert_no_payload_calls
		run ! dotfiles -V
		test ! -e "$GNUPGHOME/prompted"
		assert_no_payload_calls
	done

	cp "$root/valid" "$root/snapshot.asc"
	run -0 dotfiles -V -p secret example
	[[ $output == 'fixture contents' ]]
	for cmd in 'echo wrong' true 'secret; exit 1'; do
		run ! dotfiles -I -p "$cmd" -d "$root/manual"
		[[ $output != *fixture-passphrase* ]]
		assert_no_payload_calls
		test ! -e "$root/manual"
	done
	test ! -e "$GNUPGHOME/prompted"
	run -0 dotfiles -V example
	[[ $output == 'fixture contents' ]]
	test -e "$GNUPGHOME/prompted"
	touch "$GNUPGHOME/cancel"
	run ! dotfiles -I
	assert_no_payload_calls
}
