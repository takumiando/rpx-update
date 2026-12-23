# rpx-update

An unofficial Bash updater for the RewindPix PS135 on Linux. It prepares
the camera's SD card one pass at a time up to firmware V1.2.5.

## Dependencies

- Bash
- ExifTool
- jq
- GNU coreutils
- GNU findutils
- GNU diffutils
- util-linux with `lsblk` support for `DISK-SEQ`

With Nix, run `nix develop` from the repository root to get all dependencies
and ShellCheck. If you only downloaded the script, use

```sh
nix shell nixpkgs#bash nixpkgs#exiftool nixpkgs#jq nixpkgs#util-linux \
  nixpkgs#coreutils nixpkgs#findutils nixpkgs#diffutils
```

## Download

Save [rpx-update.sh](rpx-update.sh) and the official
`RewindPixFirmwareUpdater-0.3.5-windows-amd64.exe` from
[Google Drive](https://drive.google.com/drive/folders/1G62EbIxYOwZFj0y2CmwjgWuvTXooDNgG)
in the same directory. The script verifies the EXE and reads the firmware
without running it.

## Usage

Take a new photo, connect the camera over USB, and mount its FAT32 card.
From the download directory, replace the example path with your mount point.

```sh
chmod +x rpx-update.sh
mount="/run/media/$USER/REWINDPIX"
# mount="/media/$USER/REWINDPIX"  # Debian, Ubuntu
./rpx-update.sh inspect "$mount"
./rpx-update.sh update "$mount"
```

Check the photo and update plan before confirming. Keep the camera connected
until the script reports `prepared` and exits successfully.

1. Safely eject the card in Linux, unplug USB, and start the camera with
   the winding dial. **Do not interrupt power or touch the controls while
   the red LED flashes.** Wait for the camera to restart.
2. **After pass 1, do not take a photo.** After pass 2, take a test photo
   and check that the green LED flashes once. After each later pass,
   take a new photo.
3. Reconnect the camera, mount the card, and run `./rpx-update.sh resume`.
   Repeat until you see `Update complete`, including after the final pass.

If copying fails, leave the camera connected and use `resume` before
starting it. Run `./rpx-update.sh --help` for all options.
