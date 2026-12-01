#!/usr/bin/env bash

set -o errexit
set -o nounset
set -o pipefail

cd -- "$(dirname -- "$0")/../.."
root="$(mktemp -d "${TMPDIR:-/tmp}/dotfiles-test.XXXXXX")"
root="$(cd -- "$root" && pwd -P)"
cleanup() {
	if [[ -d $root/signer ]]; then
		gpgconf --homedir "$root/signer" --kill gpg-agent || :
	fi
	rm -rf -- "$root"
}
trap cleanup EXIT

TEST_TAR="$(command -v tar)"
export TEST_ROOT="$root" TEST_TAR
export TEST_FINGERPRINT=94EF54462AC4228840C62D985AA4C330351F0BCD
export TEST_MODE=modern TEST_FAILURE=none
export TMPDIR="$root/tmp' space"
mkdir -p "$root/bin" "$root/fixture/dotfiles" "$TMPDIR"

cat >"$root/bin/fake" <<'FAKE'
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
			https://gist.githubusercontent.com/mtth/79f9e30413a4cb8b1a9fc3fe66cdf5e5/raw/dotfiles.tar.gz.asc)
				[[ $TEST_FAILURE != snapshot-download ]]
				cp "$TEST_ROOT/snapshot.asc" "$5" ;;
			*) exit 99 ;;
		esac
		;;
	gpg)
		if [[ $* == '--no-options --dump-options' ]]; then
			if [[ $TEST_MODE == modern ]]; then
				printf '%s\n' --assert-signer
			fi
			exit 0
		fi
		[[ $1 == --no-options && $2 == --batch && $3 == --no-autostart ]]
		[[ $4 == --homedir && $5 == "$TMPDIR"/dotfiles.* ]]
		shift 5
		if [[ $1 == --import ]]; then
			[[ $TEST_FAILURE != key-import ]]
			exit
		fi
		printf '%s\n' verify >>"$TEST_ROOT/calls"
		cat "$TEST_ROOT/archive.tar.gz"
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
	pager) exec cat "$@" ;;
esac
FAKE
chmod +x "$root/bin/fake"
for name in curl gpg tar pager; do
	ln -s fake "$root/bin/$name"
done
cat >"$root/fixture/dotfiles/install.sh" <<'FIXTURE'
#!/usr/bin/env bash
printf '%s\n' install >>"$TEST_ROOT/calls"
[[ $TEST_FAILURE != install ]]
FIXTURE
chmod +x "$root/fixture/dotfiles/install.sh"
printf 'fixture contents\n' >"$root/fixture/dotfiles/example file"
"$TEST_TAR" -czf "$root/archive.tar.gz" -C "$root/fixture" dotfiles
: >"$root/signing-key.asc"
: >"$root/snapshot.asc"

run() { # ... /
	: >"$root/calls"
	PATH="$root/bin:$PATH" bash "$root/dotfiles.sh" "$@" >"$root/out" 2>&1
}

expect_failure() { # ... /
	if run "$@"; then
		printf 'expected failure for %s with %s\n' "$*" "$TEST_FAILURE" >&2
		exit 1
	fi
}

assert_no_payload_calls() { # /
	if grep -Ex 'tar|pager|install' "$root/calls"; then
		printf 'used an unverified snapshot\n' >&2
		exit 1
	fi
}

cp x/dotfiles.sh "$root/dotfiles.sh"
run -I -m -d "$root/manual"
test -x "$root/manual/dotfiles/install.sh"
[[ $(tail -n 2 "$root/calls") == $'verified\ntar' ]]
run -I -d "$root/auto"
grep -qx install "$root/calls"
run -V
grep -qx 'dotfiles/example file' "$root/out"
run -V -p pager '^dotfiles/example file$'
grep -qx 'fixture contents' "$root/out"
expect_failure -V -p pager 'no-such-file'
expect_failure -I -d "$root/manual"
test ! -s "$root/calls"
mkdir "$root/symlink"
ln -s missing "$root/symlink/dotfiles"
expect_failure -I -d "$root/symlink"
test -L "$root/symlink/dotfiles"
test ! -s "$root/calls"

for TEST_MODE in modern legacy; do
	for TEST_FAILURE in key-download key-import snapshot-download bad-signature; do
		expect_failure -I -d "$root/rejected"
		assert_no_payload_calls
		test ! -e "$root/rejected"
		expect_failure -V -p pager example
		assert_no_payload_calls
		if [[ $TEST_FAILURE == bad-signature ]]; then
			[[ $(grep -cx verify "$root/calls") == 1 ]]
		fi
	done
done
for TEST_FAILURE in wrong-key unsigned BADSIG ERRSIG EXPSIG EXPKEYSIG REVKEYSIG; do
	expect_failure -V -p pager example
	assert_no_payload_calls
done
TEST_FAILURE=none run -V
grep -qx 'dotfiles/example file' "$root/out"
TEST_FAILURE=install expect_failure -I -d "$root/install-fails"
test -x "$root/install-fails/dotfiles/install.sh"
printf 'not a tar archive\n' >"$root/archive.tar.gz"
TEST_FAILURE=none expect_failure -I -d "$root/bad-archive"
test ! -e "$root/bad-archive/dotfiles"
[[ -z $(ls -A -- "$TMPDIR") ]]
printf 'offline fixture tests passed\n'
if [[ ${1:-} == --fakes-only ]]; then
	exit 0
fi

# Use a generated key and a test-only script copy to verify the real GPG CLI.
mkdir -m 700 "$root/signer"
sign=(gpg --no-options --batch --homedir "$root/signer" --pinentry-mode loopback --passphrase '')
"${sign[@]}" --quick-generate-key 'Snapshot test <snapshot@example.invalid>' ed25519 cert 0
fingerprint="$("${sign[@]}" --with-colons --list-keys | awk -F: '$1 == "fpr" { print $10 }')"
"${sign[@]}" --quick-add-key "$fingerprint" ed25519 sign 0
"${sign[@]}" --armor --export "$fingerprint" >"$root/signing-key.asc"
"$TEST_TAR" -czf "$root/archive.tar.gz" -C "$root/fixture" dotfiles
"${sign[@]}" --armor --output - --sign "$root/archive.tar.gz" >"$root/snapshot.asc"
sed "s/^gpg_fingerprint=$TEST_FINGERPRINT$/gpg_fingerprint=$fingerprint/" \
		x/dotfiles.sh >"$root/dotfiles.sh"
TEST_FINGERPRINT="$fingerprint"
rm -- "$root/bin/gpg"
TEST_FAILURE=none run -V -p pager example || { cat "$root/out" >&2; exit 1; }
grep -qx 'fixture contents' "$root/out"
cp x/dotfiles.sh "$root/dotfiles.sh"
TEST_FINGERPRINT=94EF54462AC4228840C62D985AA4C330351F0BCD
TEST_FAILURE=none expect_failure -V -p pager example
grep -q 'snapshot signature verification failed' "$root/out"
assert_no_payload_calls
[[ -z $(ls -A -- "$TMPDIR") ]]
printf 'real GnuPG smoke test passed\n'
