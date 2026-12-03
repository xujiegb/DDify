#!/bin/sh
set -eu
. "$DDIFY_HELPER_DIR/functions.sh"

work=$(mktemp -d "$DDIFY_HELPER_DIR/regression.XXXXXX")
trap 'rm -rf "$work"' 0

(
    reset_config
    parse_host_request rocky 10 --password "" --img "" --disk "" --frpc-toml "" --post-install-hook ""
    [ -z "$PASSWORD$IMG_URL$DISK$FRPC_TOML$POST_INSTALL_HOOK" ]
    if (parse_host_options --ssh-port=) 2>/dev/null; then exit 1; fi
)

(
    OS=Linux DISK=/dev/disk/by-id/ddify-ci
    readlink() { [ "$*" = "-f /dev/disk/by-id/ddify-ci" ] && printf '/dev/vda\n'; }
    validate_target_disk() { [ "$1" = /dev/vda ]; }
    ensure_supported_sector_size() { [ "$DISK" = /dev/vda ]; }
    capture_target_disk_identity() { [ "$1" = /dev/vda ]; }
    resolve_target_disk_from_identity() { [ "$DISK" = /dev/vda ]; }
    prepare_target_disk
    [ "$DISK" = /dev/vda ]
)

(
    reset_config
    POST_INSTALL_HOOK="$work/invalid-hook"
    printf '%s\n' '#!/bin/sh' 'if true; then' > "$POST_INSTALL_HOOK"
    if (ui_optional_settings) 2>"$work/invalid-hook.log"; then exit 1; fi
    grep -Fq 'Post-install hook has invalid sh syntax' "$work/invalid-hook.log"
)

(
    curl() {
        case " $* " in
            *' --range 0-0 '*) printf 'HTTP/2 206\r\nContent-Range: bytes 0-0/60000000\r\n\r\n' ;;
            *) printf '%s\n' 'test-query-secret' >&2; return 22 ;;
        esac
    }
    [ "$(http_content_length 'https://example.test/image.qcow2?secret=test-query-secret')" = 60000000 ]
)

(
    reset_config
    TARGET_OS=rocky
    IMG_URL='https://example.test/image.qcow2.xz?signature=test-query-secret#fragment'
    # Valid fixed v2 QCOW2 header with 64 KiB clusters and 1 GiB virtual size.
    {
        printf '\121\106\111\373\000\000\000\002'
        head -c 12 /dev/zero
        printf '\000\000\000\020\000\000\000\000\100\000\000\000'
        head -c 40 /dev/zero
    } > "$work/header"
    xz -c "$work/header" > "$work/header.xz"
    curl() { cat "$work/header.xz"; }
    [ "$(probe_remote_qcow_virtual_size)" = 1073741824 ]
    http_content_length() { printf '%s\n' 60000000; }
    get_disk_size_bytes() { printf '%s\n' 10000000000; }
    calculate_disk_staging_budget
    [ "$TEMP_STAGE_SIZE_MIB" -eq 3072 ]
    printf '\001' | dd of="$work/header" bs=1 seek=16 conv=notrunc status=none
    xz -c "$work/header" > "$work/header.xz"
    if probe_remote_qcow_virtual_size; then exit 1; fi
    TARGET_OS=freebsd IMG_URL='https://example.test/image.raw.xz?signature=test-query-secret'
    image_is_freebsd_raw
)

(
    reset_config
    TARGET_OS=debian DISK=/dev/nonexistent INSTALL_TMPDIR="$work" TEMP_STAGE_SIZE_BYTES=134217728
    IMAGE_TRANSFER_BYTES=100000 IMG_URL=https://example.test/custom.qcow2
    resolve_target_disk_from_identity() { :; }
    validate_target_disk() { :; }
    ensure_supported_sector_size() { :; }
    get_disk_size_bytes() { printf '10000000000\n'; }
    confirm_destructive_write() { :; }
    release_rescue_boot_media() { :; }
    assert_target_disk_idle() { :; }
    set_image_download_limit() { IMAGE_DOWNLOAD_LIMIT_BYTES="$limit"; }
    prepare_fixed_temp_staging_partition() { printf 'disk\n' >>"$work/order"; }
    stage_source_image() {
        STAGED_IMAGE="$1/image.qcow2"
        printf '%s\n' "$1" >>"$work/order"
    }
    validate_staged_source() {
        printf 'validate\n' >>"$work/order"
        [ "$reject" = 0 ] || error "Image lacks a matching EFI bootloader"
    }
    limit=1048576 reject=1 TEMP_STAGE_MNT=/dev/mock-stage
    if (commit_disk_and_prepare_source) 2>"$work/incompatible.log"; then exit 1; fi
    grep -Fq 'Image lacks a matching EFI bootloader' "$work/incompatible.log"
    [ "$(cat "$work/order")" = "$(printf '%s\n' "$work" validate)" ]
    : >"$work/order"
    reject=0
    (commit_disk_and_prepare_source)
    [ "$(cat "$work/order")" = "$(printf '%s\n' "$work" validate disk)" ]
    : >"$work/order"
    # Large images still use bounded disk staging on the 768 MiB profile.
    limit=4096
    (commit_disk_and_prepare_source)
    [ "$(cat "$work/order")" = "$(printf '%s\n' disk /dev/mock-stage validate)" ]
)

(
    prepare_alpine_paths() { PLAN_EFI_PART=/dev/mock-partition; }
    linux_source_to_disk() { printf '/dev/mock-disk\n'; }
    freebsd_provider_to_disk() { printf '/dev/mock-disk\n'; }
    download_alpine_ram_files() { :; }
    build_alpine_apkovl() { HOST_BOOT_OVERLAY="$work/rescue-overlay"; : > "$HOST_BOOT_OVERLAY"; }
    build_freebsd_grub_efi() { :; }
    sync() { :; }
    sleep() { :; }
    reboot() { return 1; }
    shutdown() { return 1; }
    install_grub_entry_for_alpine() { schedule_grub_next_entry; }
    grub_editenv() {
        case "$2" in
            list) cat "$1" ;;
            set) printf '%s\n' "$3" > "$1" ;;
            unset) : > "$1" ;;
            *) return 1 ;;
        esac
    }
    GRUB_EDITENV_CMD=grub_editenv GRUB_ENV_PATH="$work/grubenv" DISK=/dev/mock-disk
    for previous in '' next_entry=another-system; do
        printf '%s' "$previous" >"$GRUB_ENV_PATH"
        if (trap 'ui_exit "$?"' 0; OS=Linux; prepare_and_boot_alpine_ram); then exit 1; fi
        [ "$(cat "$GRUB_ENV_PATH")" = "$previous" ]
        [ ! -e "$work/rescue-overlay" ]
    done
    printf 'next_entry=another-system\n' > "$GRUB_ENV_PATH"
    (
        trap 'ui_exit "$?"' 0
        reboot() { return 0; }
        OS=Linux
        prepare_and_boot_alpine_ram
    )
    [ "$(cat "$GRUB_ENV_PATH")" = next_entry=ddify-reinstall-alpine ]
    [ -f "$work/rescue-overlay" ]

    ensure_freebsd_boot_tools() { :; }
    efivar() { :; }
    efi_boot_variable_numbers() {
        printf '%s\n' 0000 0001
        if [ -f "$work/boot-new" ]; then printf '0002\n'; fi
    }
    efibootmgr() {
        case "${1:-}" in
            ''|-v)
                if [ -s "$work/boot-next" ]; then printf 'BootNext: %s\n' "$(cat "$work/boot-next")"; fi
                printf 'BootOrder: %s\n' "$(cat "$work/boot-order")"
                if [ -f "$work/boot-new" ]; then printf ' Boot0002* %s\n' "$ALPINE_ENTRY_TITLE"; fi
                ;;
            -a)
                [ "$2 $3 $4" = '-c -b 0002' ] || return 1
                : >"$work/boot-new"
                printf '0002,0000,0001\n' >"$work/boot-order"
                printf ' Boot0002* %s\n' "$ALPINE_ENTRY_TITLE"
                ;;
            -n) [ "$2" = -b ] || return 1; printf '%s\n' "$3" >"$work/boot-next" ;;
            -N) : >"$work/boot-next" ;;
            -o) printf '%s\n' "$2" >"$work/boot-order" ;;
            -B) [ "$2 $3" = '-b 0002' ] && rm "$work/boot-new" ;;
            *) return 1 ;;
        esac
    }
    printf '0000,0001\n' >"$work/boot-order"
    for previous in '' 0001; do
        printf '%s' "$previous" >"$work/boot-next"
        if (trap 'ui_exit "$?"' 0; OS=FreeBSD; prepare_and_boot_alpine_ram); then exit 1; fi
        [ "$(cat "$work/boot-next")" = "$previous" ]
        [ "$(cat "$work/boot-order")" = 0000,0001 ]
        [ ! -e "$work/boot-new" ]
        [ ! -e "$work/rescue-overlay" ]
    done
)
