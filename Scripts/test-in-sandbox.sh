#!/bin/bash
set -euo pipefail

repository=$(cd "$(dirname "$0")/.." && pwd)
workspace=$(mktemp -d /tmp/jyn-ftpath.XXXXXX)
port=$((20000 + RANDOM % 20000))
passphrase=sandbox-test
server_process=

cleanup() {
    [ -n "$server_process" ] && kill "$server_process" 2>/dev/null || true
    rm -rf "$workspace"
}
trap cleanup EXIT

mkdir "$workspace/files"
echo outside > "$workspace/outside"
ssh-keygen -q -t ed25519 -N '' -f "$workspace/host_key"
for type in ed25519 ecdsa rsa; do
    ssh-keygen -q -t "$type" -N "$passphrase" -f "$workspace/$type"
    cat "$workspace/$type.pub" >> "$workspace/authorized_keys"
done
cat > "$workspace/sshd_config" <<CONFIGURATION
Port $port
ListenAddress 127.0.0.1
HostKey $workspace/host_key
PidFile none
AuthorizedKeysFile $workspace/authorized_keys
StrictModes no
UsePAM no
Subsystem sftp internal-sftp
CONFIGURATION
/usr/sbin/sshd -D -f "$workspace/sshd_config" -E "$workspace/log" &
server_process=$!

export TEST_RUNNER_SFTP_PORT=$port
export TEST_RUNNER_SFTP_USER=$(id -un)
export TEST_RUNNER_SFTP_DIRECTORY=$workspace/files
export TEST_RUNNER_SFTP_OUTSIDE_FILE=$workspace/outside
export TEST_RUNNER_SFTP_PASSPHRASE=$passphrase
export TEST_RUNNER_SFTP_FINGERPRINT=$(ssh-keygen -lf "$workspace/host_key" | cut -d' ' -f2)
export TEST_RUNNER_SFTP_KEY_ED25519=$(base64 < "$workspace/ed25519" | tr -d '\n')
export TEST_RUNNER_SFTP_KEY_ECDSA=$(base64 < "$workspace/ecdsa" | tr -d '\n')
export TEST_RUNNER_SFTP_KEY_RSA=$(base64 < "$workspace/rsa" | tr -d '\n')

xcodebuild test -onlyUsePackageVersionsFromResolvedFile \
    -project "$repository/App/JynFTPath.xcodeproj" \
    -scheme JynFTPath \
    -configuration "${CONFIGURATION:-Debug}" \
    -destination 'platform=macOS' \
    -derivedDataPath "$repository/DerivedData"
