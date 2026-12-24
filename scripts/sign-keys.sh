#!/usr/bin/env bash
# Throwaway signing keys inside the RMX2020 device tree.
#   generate        create $ROM_KEYS_DIR/{releasekey,...}.{pk8,x509.pem} with development/tools/make_key
#   pack <file>     tar.gz the key directory (uploaded as the signing-keys artifact)
#   restore <file>  extract it back into $SRC/$ROM_KEYS_DIR (later stages reuse the same keys)
# Run from anywhere after `repo sync`; everything happens relative to $SRC.
set -euo pipefail
source "$(dirname "$0")/env.sh"
cmd="${1:?usage: sign-keys.sh generate|pack|restore [file]}"
cd "$SRC"

case "$cmd" in
  generate)
    make_key="development/tools/make_key"
    [[ -f "$make_key" ]] || { echo "::error::$make_key not found after repo sync"; exit 1; }
    rm -rf "$ROM_KEYS_DIR"
    mkdir -p "$ROM_KEYS_DIR"
    subject='/C=EG/ST=Giza/L=Giza/O=PixelOS/OU=Android/CN=PixelOS/emailAddress=ehabakram2010@gmail.com'
    for x in releasekey platform shared media networkstack nfc testkey bluetooth sdk_sandbox verifiedboot; do
      if ! echo "" | bash "$make_key" "$ROM_KEYS_DIR/$x" "$subject" >/dev/null 2>&1; then
        echo "::error::make_key failed for $x"
        exit 1
      fi
    done
    [[ -f "$ROM_KEYS_DIR/releasekey.pk8" && -f "$ROM_KEYS_DIR/releasekey.x509.pem" ]] \
      || { echo "::error::releasekey was not generated in $ROM_KEYS_DIR"; exit 1; }
    echo "[sign] generated throwaway signing keys in $ROM_KEYS_DIR"
    ls -1 "$ROM_KEYS_DIR"
    ;;
  pack)
    out="${2:?pack needs an output file}"
    [[ -f "$ROM_KEYS_DIR/releasekey.pk8" ]] || { echo "::error::no keys in $ROM_KEYS_DIR to pack"; exit 1; }
    mkdir -p "$(dirname "$out")"; rm -f "$out"
    tar -C "$SRC" -czf "$out" "$ROM_KEYS_DIR"
    echo "[sign] packed $ROM_KEYS_DIR -> $out"
    ;;
  restore)
    in="${2:?restore needs the archive file}"
    [[ -f "$in" ]] || { echo "::error::missing key archive $in"; exit 1; }
    rm -rf "$ROM_KEYS_DIR"
    tar -C "$SRC" -xzf "$in"
    [[ -f "$SRC/$ROM_KEYS_DIR/releasekey.pk8" && -f "$SRC/$ROM_KEYS_DIR/releasekey.x509.pem" ]] \
      || { echo "::error::bad keys archive layout in $in"; exit 1; }
    echo "[sign] restored $ROM_KEYS_DIR from $in"
    ;;
  *) echo "unknown command $cmd" >&2; exit 2 ;;
esac
