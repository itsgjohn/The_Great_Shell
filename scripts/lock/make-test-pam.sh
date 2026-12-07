#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Usage: make-test-pam.sh dir
# Makes a private PAM config folder for the lock screen checks: a service
# file `ryoku-shell` that accepts only the test password `ryoku-test`, for
# any user, and never looks at a real password. Point `[lock]
# pam_config_dir` at the folder.
#
# Stock modules only: pam_exec hands the typed password to a small script
# (expose_authtok); when it says yes, PAM skips pam_deny and ends on
# pam_permit; otherwise pam_deny answers "wrong password".
set -eu

test_password=ryoku-test

if [ "$#" -ne 1 ] || [ -z "$1" ]; then
	echo "usage: make-test-pam.sh dir" >&2
	exit 2
fi
pam_dir=$1
mkdir -p "$pam_dir"
pam_dir=$(CDPATH='' cd -- "$pam_dir" && pwd)
checker=$pam_dir/check-password.sh

# pam_exec writes the password to the script's stdin, ending in a zero byte
# on some PAM versions; tr drops it.
cat >"$checker" <<CHECKER
#!/bin/sh
typed=\$(tr -d '\\000')
[ "\$typed" = "$test_password" ]
CHECKER
chmod 700 "$checker"

cat >"$pam_dir/ryoku-shell" <<SERVICE
auth [success=1 default=ignore] pam_exec.so quiet expose_authtok $checker
auth requisite pam_deny.so
auth required pam_permit.so
account required pam_permit.so
SERVICE
