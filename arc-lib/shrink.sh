# arc-lib/shrink.sh — one pass: shrink + strip metadata + random rename
#
# Everything lands in ONE folder with a random name, so there is no manual
# "compress, then strip, then rename, then move" chain any more.
#
# Image quality stepping is reused from img.sh; the video encode mirrors the
# libopenh264 path in vid.sh (this ffmpeg has no libx264). Originals are
# never modified or deleted.

shrink_usage() {
    cat <<'EOF'
arc shrink <path> [options]

  One pass over the images and videos under <path> (recursive): shrink,
  strip all metadata, and save each result under a RANDOM name in a single
  output folder. Originals are left untouched.

  Images  quality-stepped until they fit --kb, output as --img-format.
  Videos  re-encoded with the same 1-100 quality knob as `arc vid compress`
          (libopenh264; this ffmpeg build has no libx264).

Options
  --kb <n>           image target size in KB       (default 200)
  --quality <n>      video quality 1-100           (default 75)
  --img-format <f>   jpg | webp | png              (default jpg)
  --out <dir>        output folder                 (default $WS/cleaned)
  --no-manifest      do not write the rename manifest

Output
  <random>.<ext> for every file, plus a hidden manifest
  .arc-manifest-<timestamp>.tsv recording kind, new name, original path and
  before/after sizes, so a random name can always be traced back.

Examples
  arc shrink ~/Pictures/2024
  arc shrink ~/Videos/trip --quality 55
  arc shrink photo.png --kb 120 --out /tmp/out
  arc shrink ~/DCIM --kb 150 --img-format webp
EOF
}

# A free, unguessable name in <dir> with <ext>. Never reuses an existing path.
_shrink_name() {
    local dir="$1" ext="$2" name tries=0
    while (( tries < 100 )); do
        if command -v openssl >/dev/null 2>&1; then
            name="$(openssl rand -hex 5 2>/dev/null)"
        else
            name="$(tr -dc 'a-z0-9' </dev/urandom 2>/dev/null | head -c 10)"
        fi
        [[ ${#name} -ge 6 ]] || name="$(printf '%08x%02x' $(( RANDOM * RANDOM )) $(( RANDOM % 256 )))"
        [[ -e "$dir/$name.$ext" ]] || { printf '%s\n' "$dir/$name.$ext"; return 0; }
        tries=$(( tries + 1 ))
    done
    die "could not find a free random name in $dir"
}

# Shrink one video to <dst>. Same bitrate mapping as vid.sh so both paths
# produce the same kind of output for the same quality number.
_shrink_video() {
    local src="$1" dst="$2" quality="$3" height bitrate
    height=$(ffprobe -v error -select_streams v:0 \
        -show_entries stream=height -of csv=p=0 "$src" 2>/dev/null | head -1)
    [[ "$height" =~ ^[0-9]+$ ]] || height=720
    bitrate=$(( height * quality / 100 ))
    (( bitrate >= 64 )) || bitrate=64

    ffmpeg -y -loglevel error -i "$src" \
        -vcodec libopenh264 -preset medium -b:v "${bitrate}k" \
        -map_metadata -1 -c:a aac -b:a 128k \
        -movflags +faststart "$dst" 2>/dev/null
}

# Shrink one image into <dst>. Never gives back a file bigger than the input:
# if re-encoding loses, it falls back to a strip-only re-save, and if that
# still loses it returns 1 so the caller keeps the original bytes.
# lowercased extension of a path (jpeg normalised to jpg)
_shrink_ext() {
    local e
    e="$(printf '%s' "${1##*.}" | tr '[:upper:]' '[:lower:]')"
    [[ "$e" == "jpeg" ]] && e=jpg
    printf '%s\n' "$e"
}

_shrink_image_to() {
    local src="$1" dst="$2" fmt="$3" target="$4"
    local tmp="$dst.tmp.$fmt"
    local src_size ext src_match=0
    src_size=$(stat -c%s "$src" 2>/dev/null || echo 0)
    ext="$(_shrink_ext "$src")"
    [[ "$ext" == "$fmt" ]] && src_match=1

    case "$fmt" in
        jpg)  _img_jpg  "$src" "$tmp" "$target" ;;
        webp) _img_webp "$src" "$tmp" "$target" ;;
        png)  _img_png  "$src" "$tmp" ;;
    esac
    [[ -s "$tmp" ]] || { rm -f -- "$tmp"; return 1; }

    if (( src_size > 0 )) && (( $(stat -c%s "$tmp") > src_size )); then
        if (( src_match )); then
            local plain="$dst.tmp.plain.$fmt"
            if "${IMG_MAGICK[@]}" "$src" -strip "$plain" 2>/dev/null && [[ -s "$plain" ]]; then
                if (( $(stat -c%s "$plain") <= src_size )); then
                    rm -f -- "$tmp"; mv -f -- "$plain" "$dst"; return 0
                fi
                rm -f -- "$plain"
            fi
            rm -f -- "$tmp"
            return 1                        # caller keeps the original bytes
        fi
        # a different format was requested: this is the smallest valid file
    fi
    mv -f -- "$tmp" "$dst"
}

# Shrink one video into <dst>. Same rule: if the re-encode is not smaller,
# remux with copy + metadata strip; if that is not smaller either, return 1.
_shrink_video_to() {
    local src="$1" dst="$2" quality="$3"
    local tmp="$dst.tmp.mp4" src_size
    src_size=$(stat -c%s "$src" 2>/dev/null || echo 0)

    _shrink_video "$src" "$tmp" "$quality" || { rm -f -- "$tmp"; return 1; }
    [[ -s "$tmp" ]] || { rm -f -- "$tmp"; return 1; }

    if (( src_size > 0 )) && (( $(stat -c%s "$tmp") >= src_size )); then
        rm -f -- "$tmp"
        if ffmpeg -y -loglevel error -i "$src" -map_metadata -1 -c copy \
                -movflags +faststart "$tmp" 2>/dev/null && [[ -s "$tmp" ]] \
                && (( $(stat -c%s "$tmp") < src_size )); then
            mv -f -- "$tmp" "$dst"; return 0
        fi
        rm -f -- "$tmp"
        return 1                            # caller keeps the original bytes
    fi
    mv -f -- "$tmp" "$dst"
}

shrink_run() {
    local input="" kb=200 quality=75 fmt=jpg out="$WS_CLEANED" manifest=1 fmt_given=0
    while (( $# )); do
        case "$1" in
            -h|--help) shrink_usage; return 0 ;;
            --kb)          kb="${2:-}"; shift 2 ;;
            --quality)     quality="${2:-}"; shift 2 ;;
            --img-format)  fmt="${2:-}"; fmt_given=1; shift 2 ;;
            --out)         out="${2:-}"; shift 2 ;;
            --no-manifest) manifest=0; shift ;;
            -*) die "unknown option: $1 (try: arc shrink --help)" ;;
            *) input="$1"; shift ;;
        esac
    done

    [[ -n "$input" ]] || { shrink_usage; return 1; }
    [[ "$input" == "~" ]] && input="$HOME"
    [[ "$input" == "~/"* ]] && input="$HOME/${input#~/}"
    [[ "$out" == "~" ]] && out="$HOME"
    [[ "$out" == "~/"* ]] && out="$HOME/${out#~/}"
    [[ -e "$input" ]] || die "does not exist: $input"
    [[ "$kb" =~ ^[0-9]+$ ]] || die "--kb must be a number"
    (( kb > 0 )) || die "--kb must be greater than zero"
    [[ "$quality" =~ ^[0-9]+$ ]] || die "--quality must be a number 1-100"
    (( quality >= 1 && quality <= 100 )) || die "--quality must be 1-100"
    case "$fmt" in
        jpg|webp|png) ;;
        *) die "--img-format must be jpg, webp or png" ;;
    esac
    local target_bytes=$(( kb * 1024 ))

    mkdir -p "$out" || die "cannot create $out"
    local out_abs
    out_abs="$(realpath -m "$out")"

    # Collect candidates first: a file input means just that file.
    local -a cands=()
    if [[ -f "$input" ]]; then
        cands=("$input")
    else
        mapfile -t cands < <(find "$input" -type f 2>/dev/null | sort)
    fi

    local -a imgs=() vids=()
    local f ext n_other=0
    for f in "${cands[@]}"; do
        # never pick up our own output (matters when --out is inside the input)
        [[ "$(realpath -m "$f")" == "$out_abs"/* ]] && continue
        ext="$(printf '%s' "${f##*.}" | tr '[:upper:]' '[:lower:]')"
        case "$ext" in
            jpg|jpeg|png|webp) imgs+=("$f") ;;
            mp4|m4v|mov|mkv|avi|flv|webm) vids+=("$f") ;;
            *) n_other=$(( n_other + 1 )) ;;
        esac
    done
    (( ${#imgs[@]} + ${#vids[@]} )) || die "no images or videos found in: $input"

    local manifest_file=""
    if (( manifest )); then
        manifest_file="$out/.arc-manifest-$(date +%Y%m%d_%H%M%S).tsv"
        ( umask 077
          printf 'kind\tnew_name\toriginal\tin_bytes\tout_bytes\tstatus\n' > "$manifest_file" ) \
            || die "cannot write manifest: $manifest_file"
    fi

    say "arc: shrinking ${#imgs[@]} image(s) and ${#vids[@]} video(s)"
    say "arc: kb=$kb quality=$quality img-format=$fmt"
    say "arc: output $out"
    (( n_other )) && say "arc: ignoring $n_other other file(s)"
    say ""

    if (( ${#imgs[@]} )); then
        . "$ARC_LIB_DIR/img.sh"
        _img_magick
    fi
    if (( ${#vids[@]} )); then
        need ffmpeg ffprobe
    fi

    local n_ok=0 n_fail=0 n_kept=0
    local -a failed=()
    local src dst inb outb

    for src in "${imgs[@]}"; do
        inb=$(stat -c%s "$src" 2>/dev/null || echo 0)
        # An image already inside the target keeps its own format and is only
        # stripped: re-encoding it would make it bigger for no reason.
        local sfmt use_fmt
        sfmt="$(_shrink_ext "$src")"
        case "$sfmt" in jpg|webp|png) ;; *) sfmt="$fmt" ;; esac
        use_fmt="$fmt"
        (( inb > 0 && inb <= target_bytes && ! fmt_given )) && use_fmt="$sfmt"

        dst="$(_shrink_name "$out" "$use_fmt")"
        if ! _shrink_image_to "$src" "$dst" "$use_fmt" "$target_bytes"; then
            # nothing beat the original: keep its bytes if the format already
            # matches (metadata is stripped below); otherwise this failed.
            if [[ "$sfmt" == "$use_fmt" ]] && cp -f -- "$src" "$dst" 2>/dev/null; then
                n_kept=$(( n_kept + 1 ))
            else
                rm -f -- "$dst"
                n_fail=$(( n_fail + 1 )); failed+=("$src")
                warn "image failed: $src"
                continue
            fi
        fi
        if [[ ! -s "$dst" ]]; then
            rm -f -- "$dst"
            n_fail=$(( n_fail + 1 )); failed+=("$src")
            warn "image failed: $src"
            continue
        fi
        # magick -strip already removed metadata; sweep again for anything the
        # container kept (PNG text, WebP EXIF) when exiftool is around.
        if command -v exiftool >/dev/null 2>&1; then
            exiftool -q -q -all= -overwrite_original -- "$dst" >/dev/null 2>&1
        fi
        outb=$(stat -c%s "$dst")
        n_ok=$(( n_ok + 1 ))
        printf '  img  %-5s %-12s <- %-24s %8s -> %8s\n' \
            "$use_fmt" "$(basename "$dst")" "$(basename "$src")" \
            "$(human "$inb")" "$(human "$outb")"
        (( manifest )) && printf 'img\t%s\t%s\t%s\t%s\tok\n' \
            "$(basename "$dst")" "$src" "$inb" "$outb" >> "$manifest_file"
    done

    for src in "${vids[@]}"; do
        dst="$(_shrink_name "$out" mp4)"
        inb=$(stat -c%s "$src" 2>/dev/null || echo 0)
        if ! _shrink_video_to "$src" "$dst" "$quality"; then
            # keep the original bytes, but never label an mkv as .mp4
            local vext
            vext="$(_shrink_ext "$src")"
            case "$vext" in
                mp4|m4v) ;;
                *) dst="${dst%.mp4}.$vext" ;;
            esac
            if cp -f -- "$src" "$dst" 2>/dev/null; then
                n_kept=$(( n_kept + 1 ))
            else
                rm -f -- "$dst"
                n_fail=$(( n_fail + 1 )); failed+=("$src")
                warn "video failed: $src"
                continue
            fi
        fi
        if [[ ! -s "$dst" ]]; then
            rm -f -- "$dst"
            n_fail=$(( n_fail + 1 )); failed+=("$src")
            warn "video failed: $src"
            continue
        fi
        if command -v exiftool >/dev/null 2>&1; then
            exiftool -q -q -all= -overwrite_original -- "$dst" >/dev/null 2>&1
        fi
        outb=$(stat -c%s "$dst")
        n_ok=$(( n_ok + 1 ))
        printf '  vid  %-5s %-12s <- %-24s %8s -> %8s\n' \
            "q$quality" "$(basename "$dst")" "$(basename "$src")" \
            "$(human "$inb")" "$(human "$outb")"
        (( manifest )) && printf 'vid\t%s\t%s\t%s\t%s\tok\n' \
            "$(basename "$dst")" "$src" "$inb" "$outb" >> "$manifest_file"
    done

    say ""
    say "arc: $n_ok done, $n_fail failed -> $out"
    (( n_kept )) && say "arc: $n_kept were already small, kept as-is (metadata stripped)"
    (( manifest )) && say "arc: rename map -> $manifest_file"
    if (( n_fail )); then
        say "arc: failed inputs:"
        printf '  %s\n' "${failed[@]}" >&2
        return 1
    fi
    return 0
}
