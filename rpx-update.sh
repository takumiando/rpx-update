#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C
umask 077

exe=RewindPixFirmwareUpdater-0.3.5-windows-amd64.exe
exe_hash=042b5d22a2ee1a890aba12c69b0095dea51a0e58b115acc27e1283ad2fea81ea
versions=(- V1.1.6A V1.1.6A V1.2.0 V1.2.1D V1.2.4 V1.2.5)
# Index 1 is the firmware for both shutter passes. Index 2 is the bootloader.
offsets=(0 0x8104a6 0x4b058f 0x4e9df6 0xb36c56 0x1184976 0xe5d786)
sizes=(0 3303344 32768 3303088 3304240 3306096 3305968)
hashes=(-
    fa0fca77c9f8825a8f5c6c7dedb83173886d251a05b256b49fe54def6efafc5e
    a12084119d889cdc0382c3c8ab8976c388cc37af8662e31143300aa9d01aae4b
    53645c25599e4cbeb257bcf3e57a3be00f0ee9006e3c6d991993a2f92192ed3e
    2448d407cc558b8be4511cb3e6d7ffa4540efe4c34e49dd9d56ccb3c72dbab09
    02234d292ad3d9092876d324dfe59764fff2dd5d6df21deefb0de8321ac7c427
    5ca3161f6395d5b1ccae95124893cd1fa2c4ebb3b8d67c0d211d6687fa1b219a
)

die() { printf 'Error: %s\n' "$*" >&2; exit 1; }

usage() {
    cat <<'EOF'
Usage: rpx-update.sh [--exe FILE] inspect MOUNT
       rpx-update.sh [--exe FILE] update [--reinstall | --recovery] MOUNT
       rpx-update.sh [--exe FILE] resume [MOUNT]

Inspect a PS135 photo, prepare one update pass, or resume after a restart.
The official Windows updater 0.3.5 is read as data only.
Recovery reinstalls the bootloader and all six passes.
EOF
}

confirm() {
    local answer
    [[ -t 0 ]] || die "Interactive confirmation required"
    printf '%s\nType %s to confirm: ' "$1" "$2"
    IFS= read -r answer && [[ $answer == "$2" ]] || die "Cancelled"
}

digest() {
    local sum
    sum=$(sha256sum) || return 1
    printf '%s' "${sum%% *}"
}

image() {
    local i=$1 pos=${2:-0}
    dd if=/proc/self/fd/7 bs=1M iflag=skip_bytes,count_bytes status=none \
        skip=$((offsets[i] + pos)) count=$((sizes[i] - pos))
}

verify_package() {
    local i sum
    [[ -f $exe ]] || die "Missing $exe (use --exe FILE)"
    exec 7<"$exe"
    sum=$(digest </proc/self/fd/7)
    [[ $sum == "$exe_hash" ]] || die "Expected the unmodified Windows updater 0.3.5"
    for i in {1..6}; do
        sum=$(image "$i" | digest)
        [[ $sum == "${hashes[i]}" ]] || die "Invalid embedded image $i"
    done
    echo "Verified Windows updater 0.3.5 and all six embedded files."
}

start_pass() {
    case $1 in
        V1.1.3) pass=1 ;;
        V1.1.6A) pass=3 ;;
        V1.2.0|V1.2.1B) pass=4 ;;
        V1.2.1D|V1.2.2A|V1.2.3B) pass=5 ;;
        V1.2.4) pass=6 ;;
        V1.2.5) pass=7 ;;
        *) die "Unsupported firmware version" ;;
    esac
}

read_photo() {
    local -a entries
    local entry file size exif_hash
    [[ -d DCIM && ! -L DCIM ]] || die "Missing DCIM directory"
    mapfile -d '' -n 20002 -t entries < <(
        find DCIM -xdev -printf '%T@ %y %p\0' | head -z -n 20002 | sort -zrn
    )
    wait "$!" || die "DCIM scan failed or exceeded the limit"
    (( ${#entries[@]} <= 20001 )) || die "DCIM scan limit exceeded"
    for entry in "${entries[@]}"; do
        entry=${entry#* }
        file=${entry#* }
        [[ $entry == 'f '* && ${file,,} =~ \.jpe?g$ ]] || continue
        printf 'Newest JPEG: %q\n' "$file"
        version=$(exiftool -config '' -j -FileType -IFD0:Make -IFD0:Model -IFD0:Software "$file" |
            jq -er '.[0] | select(.FileType == "JPEG" and (.Make|ascii_downcase) == "rewindpix"
                and .Model == "PS135") | .Software
                | select(type=="string" and test("^V[0-9A-Z.]+\\z"))'
        ) || die "Newest JPEG lacks valid RewindPix PS135 EXIF metadata"
        size=$(stat -c %s -- "$file")
        exif_hash=$(exiftool -config '' -b -EXIF "$file" | digest)
        # Keep the photo ID JSON-encoded because Bash strings cannot contain NUL bytes.
        photo=$(jq -cn --arg path "$file" --arg size "$size" --arg hash "$exif_hash" \
            '[$path|@json] + [$size,$hash] | join("\u0000")')
        printf 'RewindPix PS135  %s\n' "$version"
        return
    done
    die "No JPEG in DCIM"
}

# Keep the working directory pinned to the original filesystem across mount changes.
card_info() {
    local dev id boot
    [[ . -ef $mount ]] || return 1
    dev=$(stat -c '%Hd:%Ld' .) || return 1
    boot=$(</proc/sys/kernel/random/boot_id) || return 1
    id=$(findmnt -J -o ID,MAJ:MIN,FSROOT,FSTYPE,VFS-OPTIONS -M "$mount" |
        jq -er --arg dev "$dev" '.filesystems | select(length==1) | .[0]
            | select(."maj:min"==$dev and .fsroot=="/" and .fstype=="vfat"
              and (."vfs-options"|split(",")|index("rw"))) | .id'
    ) || return 1
    lsblk -Jb -o \
        NAME,MAJ:MIN,TYPE,TRAN,FSTYPE,FSVER,UUID,PARTUUID,SERIAL,SIZE,RO,MOUNTPOINTS,DISK-SEQ |
        jq -ec --arg dev "$dev" --arg suffix ":$boot:$id" '
            .blockdevices[] | select(.type=="disk" and .tran=="usb" and .ro==false and ."disk-seq")
            | select(all(recurse(.children[]?) | .mountpoints[]?;
                . != "/" and . != "/boot" and . != "/boot/efi" and . != "/efi"
                and . != "/usr" and . != "/var" and . != "/home" and . != "[SWAP]"))
            | . as $disk | (.,.children[]?)
            | select(."maj:min"==$dev and .ro==false and .fstype=="vfat"
                and .fsver=="FAT32" and (.uuid|length)>0 and .size>0)
            | {card:([.uuid,.size,.partuuid,$disk.serial]|tojson),
               mount:(($disk."disk-seq"|tostring)+$suffix)}'
}

check_card() {
    local current
    current=$(card_info) && [[ $current == "$identity" ]] || die "Card or mount changed"
}

check_space() {
    local stats unit blocks i need=$((16*1024*1024))
    stats=$(stat -fc '%S %a' .)
    read -r unit blocks <<<"$stats"
    (( unit > 0 && unit <= 1073741824 )) || die "Invalid allocation unit"
    for i in "${images[@]}"; do
        need=$((need + (sizes[i]+unit-1)/unit*unit))
    done
    printf 'Free %s bytes, required %s bytes (including reserve)\n' "$((blocks*unit))" "$need"
    (( blocks*unit >= need )) || die "Insufficient free space"
}

filename() {
    if (( $1 == 2 )); then echo LD98565A.bin; else echo FW_X94A.bin; fi
}

stage() {
    case $1 in
        1|2) echo '1 2' ;;
        [3-6]) echo "$1" ;;
        *) echo '' ;;
    esac
}

matches() {
    local sum
    [[ -f $1 && ! -L $1 ]] || return 1
    sum=$(digest <"$1") && [[ $sum == "${hashes[$2]}" ]]
}

check_files() {
    local file i name
    for file in *.[bB][iI][nN]; do
        for i in "$@"; do
            name=$(filename "$i")
            if [[ ${file,,} == "${name,,}" ]] && matches "$file" "$i"; then
                continue 2
            fi
        done
        die "Conflicting firmware: $(printf %q "$file")"
    done
}

verify_files() {
    local i name
    check_files "${images[@]}"
    for i in "${images[@]}"; do
        name=$(filename "$i")
        matches "$name" "$i" || die "Verification failed for $name"
    done
}

save_session() {
    local tmp
    tmp=$(mktemp "$state/session-XXXXXXXX")
    jq -n --argjson id "$identity" --arg path "$mount" --arg phase "$1" \
        --argjson pass "$pass" --argjson prior "$prior" --argjson photo "$photo" \
        '$id + {$path,$phase,$pass,$prior,$photo}' >"$tmp"
    sync "$tmp"
    mv -fT -- "$tmp" "$journal"
    sync "$state"
}

instructions() {
    echo "Pass $pass/6 prepared. Safely eject in Linux, wait for success, then unplug USB."
    echo "Use the winding dial to start. Do not interrupt power or touch the controls"
    echo "while the red LED flashes. Wait for it to stop and the camera to restart."
    case $pass in
        1) echo "Do NOT take a photo between passes 1 and 2." ;;
        2) echo "Take a test photo. Confirm that the green LED flashes exactly once." ;;
        *) echo "Take a new photo." ;;
    esac
    echo "Reconnect, mount the card and run rpx-update.sh resume."
}

load_session() {
    saved=$(jq -ces 'select(length==1) | .[0] |
        select((.phase=="Writing" or .phase=="Prepared") and
          (.pass|IN(1,2,3,4,5,6)) and (.prior==.pass-1 or (.prior==0 and .pass!=2))
          and (.path|startswith("/")) and (.photo|type=="string" and length>0)
          and (.mount|type=="string" and length>0))' "$journal") || die "Invalid session"
}

resume_pass() {
    local phase last_photo
    jq -e --argjson id "$identity" '.card==$id.card' <<<"$saved" >/dev/null ||
        die "Reconnect the original card"
    pass=$(jq -r .pass <<<"$saved")
    phase=$(jq -r .phase <<<"$saved")
    last_photo=$(jq -c .photo <<<"$saved")
    echo "Session: pass $pass $phase"
    if [[ $phase == Prepared ]] &&
        jq -e --argjson id "$identity" '.mount==$id.mount' <<<"$saved" >/dev/null; then
        read -ra images <<<"$(stage "$pass")"
        verify_files
        instructions
        exit 0
    fi
    if [[ $phase == Writing || $pass == 1 ]]; then
        [[ $photo == "$last_photo" ]] ||
            die "Photo changed during copying or between shutter passes"
    else
        [[ $photo != "$last_photo" ]] || die "Take a new photo after installation"
        [[ $version == "${versions[pass]}" ]] || die "Expected ${versions[pass]}, found $version"
    fi
    if [[ $phase == Writing ]]; then
        prior=$(jq -r .prior <<<"$saved")
        retry=1
        if [[ $action == resume ]]; then
            confirm "Confirm the interrupted pass has NOT been installed." retry
        fi
    else
        prior=$pass
        read -ra images <<<"$(stage "$pass")"
        check_files "${images[@]}"
        if [[ $action == resume ]]; then
            if (( pass == 2 )); then
                confirm "Camera restarted and the test shot gave one green flash." installed
            else
                confirm "Confirm pass $pass was installed and the camera restarted." installed
            fi
            if (( pass == 6 )); then
                check_card
                rm -- "$journal"
                sync "$state"
                echo "Update complete. V1.2.5 confirmed."
                exit 0
            fi
        fi
        pass=$((pass+1))
    fi
}

preflight() {
    local i tmp bytes
    check_files "${images[@]}" "${previous[@]}"
    for i in "${images[@]}"; do
        tmp=.rp-${hashes[i]:0:16}.tmp
        if [[ -e $tmp || -L $tmp ]]; then
            [[ $retry == 1 && -f $tmp && ! -L $tmp ]] || die "Unexpected file $tmp"
            bytes=$(stat -c %s "$tmp")
            (( bytes <= sizes[i] )) || die "Oversized partial copy $tmp"
            cmp -s -n "$bytes" -i "0:${offsets[i]}" "$tmp" /proc/self/fd/7 ||
                die "Unrecognized partial copy $tmp"
        fi
    done
    if [[ -n $identity ]]; then check_space; fi
}

prepare() {
    local i name tmp bytes
    check_card
    preflight
    save_session Writing
    echo "Keep the camera connected. Do not start it unless preparation succeeds."
    for i in "${images[@]}"; do
        tmp=.rp-${hashes[i]:0:16}.tmp
        echo "Staging $(filename "$i")"
        if (( retry )) && [[ -f $tmp ]]; then
            bytes=$(stat -c %s "$tmp")
            image "$i" "$bytes" >>"$tmp"
        else
            (set -C; image "$i" >"$tmp")
        fi
        sync "$tmp"
        matches "$tmp" "$i" || die "Staged file failed verification"
    done
    for i in "${images[@]}"; do
        check_card
        check_files "${images[@]}" "${previous[@]}"
        name=$(filename "$i")
        tmp=.rp-${hashes[i]:0:16}.tmp
        matches "$tmp" "$i" || die "Staged file changed"
        if [[ -e $name ]]; then
            mv -fT -- "$tmp" "$name"
        else
            mv -nT -- "$tmp" "$name"
            [[ ! -e $tmp ]] || die "Destination changed"
        fi
        sync .
    done
    if (( pass == 3 && prior == 2 )) && [[ -e LD98565A.bin ]]; then
        check_card
        matches LD98565A.bin 2 || die "Bootloader changed"
        rm -- LD98565A.bin
        sync .
    fi
    verify_files
    check_card
    save_session Prepared
    instructions
}

main() {
    local action='' mode='' mount='' state journal saved='' identity=''
    local pass prior=0 retry=0 version photo before n files tool
    local -a images previous
    shopt -s nullglob dotglob
    while (( $# )); do
        case $1 in
            -h|--help) usage; return ;;
            --exe) exe=${2:?Missing EXE path}; shift ;;
            --reinstall|--recovery) [[ -z $mode ]] || die "Choose one mode"; mode=$1 ;;
            -*) die "Unknown option: $1" ;;
            *)
                if [[ -z $action ]]; then action=$1
                elif [[ -z $mount ]]; then mount=$1
                else die "Too many arguments"; fi ;;
        esac
        shift
    done
    [[ $action == update || -z $mode ]] || die "Use $mode with update"
    case $action in
        update|inspect) [[ -n $mount ]] || die "Specify the mount point" ;;
        resume) ;;
        *) usage >&2; exit 2 ;;
    esac
    for tool in exiftool jq findmnt lsblk flock cmp; do
        command -v "$tool" >/dev/null || die "Missing dependency: $tool"
    done
    verify_package
    state=${XDG_STATE_HOME:-$HOME/.local/state}
    [[ $state == /* ]] || state=$HOME/.local/state
    state=$state/rpx-update
    journal=$state/session.json
    if [[ $action != inspect ]]; then
        mkdir -p -- "$state"
        exec 8<"$state"
        flock -n 8 || die "Another updater is running"
        if [[ $action == resume ]]; then
            [[ -f $journal ]] || die "No session to resume"
            load_session
            if [[ -z $mount ]]; then mount=$(jq -r .path <<<"$saved"); fi
        elif [[ -e $journal ]]; then
            die "Unfinished session. Use resume"
        fi
    fi

    mount=$(realpath -e -- "$mount")
    cd -P -- "$mount"
    if identity=$(card_info); then
        printf 'Camera mount: %q\n' "$mount"
        if [[ $action == inspect && -f $journal ]]; then load_session; fi
        if [[ $action != inspect ]]; then
            [[ $(stat -c %d .) != "$(stat -c %d "$state")" ]] || die "Store progress off the camera"
        fi
    else
        [[ $action == inspect ]] || die "Select a writable USB FAT32 mount"
        identity=''
        echo "Photo inspection only. Not a verified write target."
    fi
    read_photo
    start_pass "$version"
    if [[ -n $saved ]]; then
        resume_pass
    elif [[ $mode == --recovery ]]; then
        confirm "Recovery reinstalls the BOOTLOADER and all six passes." recovery
        pass=1
    elif [[ $mode == --reinstall ]]; then
        (( pass == 7 )) || die "Reinstall requires V1.2.5"
        pass=6
    fi
    if (( pass == 7 )); then
        if [[ $action == inspect && $prior == 0 ]]; then check_files; fi
        echo "Already at V1.2.5"
        return
    fi
    for ((n=pass; n<=6; n++)); do
        files=FW_X94A.bin
        if (( n <= 2 )); then files+=' + LD98565A.bin'; fi
        echo "Pass $n/6  ${versions[n]}  $files"
    done
    read -ra images <<<"$(stage "$pass")"
    read -ra previous <<<"$(stage "$prior")"
    preflight
    if [[ $action == inspect ]]; then return; fi
    echo "Confirm backup, at least two battery bars and the photo shown above."
    confirm "Prepare only pass $pass on $(printf %q "$mount")?" update
    before=$photo
    read_photo
    [[ $photo == "$before" ]] || die "Newest photo changed"
    prepare
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    main "$@"
fi
