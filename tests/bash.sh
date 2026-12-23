#!/usr/bin/env bash
# Run from the project root with the official EXE in the current directory.
set -euo pipefail
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export XDG_STATE_HOME=$tmp/state
journal=$XDG_STATE_HOME/rpx-update/session.json
export card="$tmp/Test card"
mkdir -p "$card/DCIM"

shot() {
    local file="$card/DCIM/IMG $1.JPG"
    printf '\xff\xd8\xff\xda\x00\x08\x01\x01\0\0\x3f\0\xff\xd9' >"$file"
    exiftool -config '' -q -overwrite_original -IFD0:Make=RewindPix \
        -IFD0:Model=PS135 -IFD0:Software="$2" "$file"
}

# Model only the hardware and the user's confirmation. Exercise the real CLI,
# JSON parsers, image copies, hash checks and session writes in a private folder.
simulate() {
    bash -s -- "$@" <<'FIXTURE'
        source ./rpx-update.sh
        confirm() { [[ $PWD == "$card" ]] || exit 1; }
        stat() {
            if [[ $* == "-c %d $XDG_STATE_HOME/rpx-update" ]]; then echo 0
            else command stat "$@"; fi
        }
        findmnt() {
            [[ $PWD == "$card" ]] || return 1
            jq -n --arg dev "$(stat -c "%Hd:%Ld" .)" \
                '{filesystems:[{id:42,"maj:min":$dev,fsroot:"/",fstype:"vfat","vfs-options":"rw"}]}'
        }
        lsblk() {
            jq -n --arg dev "$(stat -c "%Hd:%Ld" .)" --arg uuid "${uuid:-abc}" \
                --arg fs "${fs:-FAT32}" --argjson seq "$seq" '
                {blockdevices:[{type:"disk",tran:"usb",ro:false,"disk-seq":$seq,
                 children:[{type:"part","maj:min":$dev,ro:false,fstype:"vfat",fsver:$fs,
                 uuid:$uuid,size:12345678}]}]}'
        }
        main "$@"
FIXTURE
}

reject() {
    local message=$1
    shift
    if "$@" >"$tmp/error" 2>&1; then echo "Unexpected success: $*" >&2; exit 1; fi
    grep -F "$message" "$tmp/error" || { cat "$tmp/error"; exit 1; }
}

shot 0 V1.1.3
./rpx-update.sh inspect "$card"
[[ ! -e $journal ]]
reject "USB FAT32" ./rpx-update.sh update "$card"
reject "unmodified" ./rpx-update.sh --exe README.md inspect "$card"
export seq=1
fs=FAT16 reject "USB FAT32" simulate update "$card"
echo keep >"$card/other.BIN"
reject "Conflicting firmware" simulate update "$card"
[[ $(<"$card/other.BIN") == keep ]]
rm "$card/other.BIN"

simulate update "$card"
simulate resume
seq=2
uuid=different reject "original card" simulate resume
simulate resume
seq=3
reject "new photo" simulate resume
shot 2 V1.2.4
reject "Expected V1.1.6A" simulate resume
shot 2 V1.1.6A
simulate resume
[[ ! -e $card/LD98565A.bin ]]

# Restore a partially written file and the journal state preceding its rename.
jq '.phase="Writing"' "$journal" >"$tmp/writing"
mv "$tmp/writing" "$journal"
partial="$card/.rp-53645c25599e4cbe.tmp"
echo unknown >"$partial"
reject "Unrecognized partial copy" simulate resume
head -c 512 "$card/FW_X94A.bin" >"$partial"
rm "$card/FW_X94A.bin"
simulate resume
[[ ! -e $partial && -f $card/FW_X94A.bin ]]

for version in V1.2.0 V1.2.1D V1.2.4 V1.2.5; do
    shot "$seq" "$version"
    seq=$((seq+1))
    simulate resume
done
[[ ! -e $journal ]]
simulate update "$card"
[[ ! -e $journal ]]
simulate update --reinstall "$card"
jq -e '.pass == 6 and .phase == "Prepared"' "$journal" >/dev/null
seq=8
shot 7 V1.2.5
simulate resume
rm "$card/FW_X94A.bin"
simulate update --recovery "$card"
jq -e '.pass == 1 and .phase == "Prepared"' "$journal" >/dev/null
[[ -f $card/LD98565A.bin ]]
echo "Bash updater tests passed."
