#!/usr/bin/env bash
set -euo pipefail

ARCHIVE_ROOT="https://rthkaod2022.akamaized.net/m4a/radio/archive/radio2"
OUTDIR="/Users/wai/Dropbox/music/rthk"

# Defaults
DAYS=1
FALLBACK=0
BITRATE="192k"
AUTO_IMPORT=1   # 1 = import into Apple Music, 0 = don't
ALL_PROGRAMS=(musicangel musiclife keepuco musiclover subtle_sensuality)
ARTIST="RTHK Radio 2"
ARTWORK_DIR="${OUTDIR}/.artwork"
GENRE="Cantopop/HK-Pop"
ALL_LAST_WEEK=0
SPLIT_PROGRAM="keepuco"         # only split this programme
ALBUM_ARTIST="RTHK Radio 2"     # important for iCloud / iPhone sync

# Generic fallback cover (RTHK Radio 2 logo)
ART_FALLBACK_URL="https://tunein.com/radio/RTHK-Radio-2-948-s14488/"  # has the logo image

usage() {
  cat <<'EOF'
Usage:
  ./rthk-getmusic.sh <program> [YYYY-MM-DD] [--days N] [--fallback N] [--bitrate 192k] [--no-import]

Programs:
  musiclife   - Music Life
  musicangel  - Music Angel
  keepuco     - Keep U Co
  musiclover  - Music Lover
  subtle_sensuality - Subtle Sensuality
EOF
}

err(){ echo "Error: $*" >&2; }
log(){ echo "$*"; }

PROGRAM="${1:-}"
[[ -z "$PROGRAM" ]] && usage && exit 1

START_DATE="${2:-}"
shift || true
if [[ -n "${START_DATE:-}" && "${START_DATE:-}" != --* ]]; then
  shift || true
else
  START_DATE=""
fi

while [[ $# -gt 0 ]]; do
  case "$1" in
    --days)       DAYS="${2:-}"; shift 2 ;;
    --fallback)   FALLBACK="${2:-}"; shift 2 ;;
    --bitrate)    BITRATE="${2:-}"; shift 2 ;;
    --no-import)  AUTO_IMPORT=0; shift 1 ;;
    --h|--help)    usage; exit 0 ;;
    --all-last-week)  ALL_LAST_WEEK=1;DAYS=7;shift ;;
    *) err "Unknown option: $1"; usage; exit 1 ;;
  esac
done

[[ "$DAYS" =~ ^[0-9]+$ ]] || { err "--days must be an integer"; exit 1; }
[[ "$FALLBACK" =~ ^[0-9]+$ ]] || { err "--fallback must be an integer"; exit 1; }
[[ "$DAYS" -ge 1 ]] || { err "--days must be >= 1"; exit 1; }

case "$PROGRAM" in
  musiclife|musicangel|keepuco|musiclover|subtle_sensuality) program_path="$PROGRAM" ;;
  *) err "Unknown program: $PROGRAM"; usage; exit 1 ;;
esac

# Pretty names for tags
program_pretty() {
  case "$PROGRAM" in
    musiclife)  echo "音樂中年" ;;
    musicangel) echo "Music Angel" ;;
    keepuco)    echo "輕談淺唱不夜" ;;
    musiclover) echo "音樂情人" ;;
    subtle_sensuality) echo "恬淡情懷" ;;
    *)          echo "$PROGRAM" ;;
  esac
}

mkdir -p "$ARTWORK_DIR"

artwork_url_for_program() {
  # Prefer programme-specific cover if known; else fallback.
  case "$PROGRAM" in
    musicangel)
      echo "https://www.rthk.hk/radio/radio2/programme/musicangel"
      ;;
    musiclife)
      echo "https://www.rthk.hk/radio/radio2/programme/musiclife"
      ;;
    # For these, we fall back to a generic Radio 2 logo unless you provide your own image.
    keepuco|musiclover|subtle_sensuality)
      echo "$ART_FALLBACK_URL"
      ;;
    *)
      echo "$ART_FALLBACK_URL"
      ;;
  esac
}

# If user provides their own artwork file, we use it:
#   /Users/wai/Dropbox/music/rthk/.artwork/<program>.jpg
# Otherwise, we try to download something from the mapped URL (best-effort),
# and if that fails, we keep going without artwork.
get_artwork_file() {
  local out="${ARTWORK_DIR}/${PROGRAM}.jpg"

  # user override
  if [[ -f "$out" ]]; then
    echo "$out"
    return 0
  fi

  local src
  src="$(artwork_url_for_program)"

  # Best-effort: use curl to fetch the page, then try to extract the first jpg/png URL.
  # (Works for many pages; if it fails, we just skip artwork.)
  local page tmp
  tmp="$(mktemp)"
  if curl -fsSL "$src" -o "$tmp" 2>/dev/null; then
    # crude but effective: pull first .jpg/.png URL from HTML
    local img
    img="$(grep -Eo 'https?://[^"]+\.(jpg|jpeg|png)' "$tmp" | head -n 1 || true)"
    if [[ -n "${img:-}" ]]; then
      # download image
      if curl -fsSL "$img" -o "$out" 2>/dev/null; then
        rm -f "$tmp"
        echo "$out"
        return 0
      fi
    fi
  fi
  rm -f "$tmp"

  # no artwork
  return 1
}

command -v ffmpeg >/dev/null 2>&1 || { err "ffmpeg not found (brew install ffmpeg)"; exit 1; }
command -v curl   >/dev/null 2>&1 || { err "curl not found"; exit 1; }

mkdir -p "$OUTDIR"

is_macos(){ [[ "$(uname -s)" == "Darwin" ]]; }

ymd_to_epoch() {
  local d="$1"
  if is_macos; then
    date -j -f "%Y-%m-%d" "$d" "+%s" 2>/dev/null || return 1
  else
    date -d "$d" "+%s" 2>/dev/null || return 1
  fi
}

epoch_to_yyyymmdd() {
  local s="$1"
  if is_macos; then
    date -r "$s" "+%Y%m%d"
  else
    date -d "@$s" "+%Y%m%d"
  fi
}

# YYYYMMDD -> YYYY-MM-DD (for nice title/date tags)
yyyymmdd_to_iso() {
  local ymd="$1"
  echo "${ymd:0:4}-${ymd:4:2}-${ymd:6:2}"
}

today_midnight_epoch() {
  if is_macos; then
    date -j -f "%Y-%m-%d" "$(date "+%Y-%m-%d")" "+%s"
  else
    date -d "$(date "+%Y-%m-%d")" "+%s"
  fi
}

# Apple Music import (macOS only). Skips if already in library by file location.
import_to_music() {
  local file="$1"
  [[ "$AUTO_IMPORT" -eq 1 ]] || return 0
  is_macos || return 0

  # Always add; avoid querying location (which can error on Dropbox/iCloud paths)
  /usr/bin/osascript <<EOF >/dev/null
set f to POSIX file "$file" as alias
tell application "Music"
  activate
  add f to library playlist 1
end tell
EOF
}

url_exists() {
  local url="$1"
  local code
  code="$(curl -sSIL -o /dev/null -w "%{http_code}" "$url" || true)"
  [[ "$code" == 2* || "$code" == 3* ]]
}

split_keepuco_into_two_parts() {
  local src="$1"        # m3u8 url
  local base_out="$2"   # /path/to/file_base (no .mp3)
  local album="$3"
  local title_base="$4"
  local iso_date="$5"
  local artfile="${6:-}"  # optional jpg

  # duration in seconds (ffprobe comes with ffmpeg)
  local duration
  duration="$(ffprobe -v error -show_entries format=duration \
    -of default=noprint_wrappers=1:nokey=1 "$src" 2>/dev/null || true)"

  if [[ -z "${duration:-}" ]]; then
    err "ffprobe could not determine duration; falling back to single-file encode."
    return 1
  fi

  duration="${duration%.*}"
  if [[ "$duration" -lt 60 ]]; then
    err "Duration too short to split (${duration}s); falling back to single-file encode."
    return 1
  fi

  local half=$(( duration / 2 ))
  local len1="$half"
  local len2=$(( duration - half ))

  for part in 1 2; do
    local start=0 len="$len1"
    [[ "$part" -eq 2 ]] && start="$half" && len="$len2"

    local outfile="${base_out}_part${part}.mp3"
    local title="${title_base} (Part ${part})"

    if [[ -f "$outfile" ]]; then
      log "↷ exists: $outfile"
      import_to_music "$outfile" || true
      continue
    fi

    if [[ -n "${artfile:-}" && -f "$artfile" ]]; then
      ffmpeg -hide_banner -loglevel warning \
        -ss "$start" -t "$len" -i "$src" \
        -i "$artfile" \
        -map 0:a -map 1:v \
        -c:a libmp3lame -b:a "$BITRATE" -ar 44100 \
        -c:v mjpeg -id3v2_version 3 \
        -metadata artist="$ARTIST" \
        -metadata album_artist="$ALBUM_ARTIST" \
        -metadata album="$album" \
        -metadata title="$title" \
        -metadata genre="$GENRE" \
        -metadata date="$iso_date" \
        -metadata year="${iso_date:0:4}" \
        -metadata track="${part}/2" \
        -metadata comment="Source: RTHK Radio 2 archive (${PROGRAM})" \
        -metadata:s:v title="Album cover" \
        -metadata:s:v comment="Cover (front)" \
        -disposition:v attached_pic \
        "$outfile"
    else
      ffmpeg -hide_banner -loglevel warning \
        -ss "$start" -t "$len" -i "$src" \
        -vn \
        -c:a libmp3lame -b:a "$BITRATE" -ar 44100 \
        -metadata artist="$ARTIST" \
        -metadata album_artist="$ALBUM_ARTIST" \
        -metadata album="$album" \
        -metadata title="$title" \
        -metadata genre="$GENRE" \
        -metadata date="$iso_date" \
        -metadata year="${iso_date:0:4}" \
        -metadata track="${part}/2" \
        -metadata comment="Source: RTHK Radio 2 archive (${PROGRAM})" \
        "$outfile"
    fi

    log "  saved: $outfile"
    log "  importing into Apple Music..."
    import_to_music "$outfile" || true
  done

  return 0
}

download_for_day() {
  local target_epoch="$1"
  local target_ymd="$2"

  local found=""
  local used_ymd=""
  local used_epoch=""

  # Find a valid URL (with fallback)
  for ((k=0; k<=FALLBACK; k++)); do
    used_epoch=$(( target_epoch - (k * 86400) ))
    used_ymd="$(epoch_to_yyyymmdd "$used_epoch")"
    local url="${ARCHIVE_ROOT}/${program_path}/m4a/${used_ymd}.m4a/master.m3u8"
    if url_exists "$url"; then
      found="$url"
      break
    fi
  done

  if [[ -z "$found" ]]; then
    log "✘ ${PROGRAM} ${target_ymd}: not found"
    return 0
  fi

  local pretty_prog
  pretty_prog="$(program_pretty)"
  local iso_date
  iso_date="$(yyyymmdd_to_iso "$used_ymd")"

  local title="${pretty_prog} - ${iso_date}"
  local album="${pretty_prog}"
  local base_out="${OUTDIR}/rthk_radio2_${PROGRAM}_${used_ymd}"

  # Artwork (optional)
  local artfile=""
  if get_artwork_file >/dev/null 2>&1; then
    artfile="$(get_artwork_file)"
  fi

  # ✅ Split into 2 parts ONLY for keepuco
  if [[ "$PROGRAM" == "$SPLIT_PROGRAM" ]]; then
    log "✔ ${PROGRAM} ${target_ymd} → ${used_ymd} (split 2 parts)"
    log "  $found"
    if split_keepuco_into_two_parts "$found" "$base_out" "$album" "$title" "$iso_date" "${artfile:-}"; then
      return 0
    else
      log "  split failed; falling back to single track"
    fi
  fi

  # Default: single-track encode
  local outfile="${base_out}.mp3"

  if [[ -f "$outfile" ]]; then
    log "↷ exists: $outfile"
    import_to_music "$outfile" || true
    return 0
  fi

  log "✔ ${PROGRAM} ${target_ymd} → ${used_ymd}"
  log "  $found"

  if [[ -n "${artfile:-}" && -f "$artfile" ]]; then
    ffmpeg -hide_banner -loglevel warning \
      -i "$found" \
      -i "$artfile" \
      -map 0:a -map 1:v \
      -c:a libmp3lame -b:a "$BITRATE" -ar 44100 \
      -c:v mjpeg \
      -id3v2_version 3 \
      -metadata artist="$ARTIST" \
      -metadata album_artist="$ALBUM_ARTIST" \
      -metadata album="$album" \
      -metadata title="$title" \
      -metadata genre="$GENRE" \
      -metadata date="$iso_date" \
      -metadata year="${iso_date:0:4}" \
      -metadata track="1/1" \
      -metadata comment="Source: RTHK Radio 2 archive (${PROGRAM})" \
      -metadata:s:v title="Album cover" \
      -metadata:s:v comment="Cover (front)" \
      -disposition:v attached_pic \
      "$outfile"
  else
    ffmpeg -hide_banner -loglevel warning \
      -i "$found" \
      -vn \
      -c:a libmp3lame -b:a "$BITRATE" -ar 44100 \
      -metadata artist="$ARTIST" \
      -metadata album_artist="$ALBUM_ARTIST" \
      -metadata album="$album" \
      -metadata title="$title" \
      -metadata genre="$GENRE" \
      -metadata date="$iso_date" \
      -metadata year="${iso_date:0:4}" \
      -metadata track="1/1" \
      -metadata comment="Source: RTHK Radio 2 archive (${PROGRAM})" \
      "$outfile"
  fi

  log "  saved: $outfile"
  log "  importing into Apple Music..."
  import_to_music "$outfile" || {
    err "Apple Music import failed (allow Terminal to control Music in macOS privacy settings)."
  }

  return 0
}

# Start epoch
if [[ -z "$START_DATE" ]]; then
  START_EPOCH="$(today_midnight_epoch)"
else
  START_EPOCH="$(ymd_to_epoch "$START_DATE")" || { err "Invalid date. Use YYYY-MM-DD"; exit 1; }
fi

START_YMD="$(epoch_to_yyyymmdd "$START_EPOCH")"

log "Programme : $PROGRAM"
log "Start     : $START_YMD"
log "Days      : $DAYS"
log "Fallback  : $FALLBACK"
log "Bitrate   : $BITRATE"
log "OutputDir : $OUTDIR"
log "Import    : $([[ "$AUTO_IMPORT" -eq 1 ]] && echo "Apple Music" || echo "off")"
echo

run_for_current_program() {
  for ((i=0; i<DAYS; i++)); do
    epoch=$(( START_EPOCH - (i * 86400) ))
    ymd="$(epoch_to_yyyymmdd "$epoch")"
    download_for_day "$epoch" "$ymd"
  done
}

if [[ "$ALL_LAST_WEEK" -eq 1 ]]; then
  for PROGRAM in "${ALL_PROGRAMS[@]}"; do
    echo
    echo "===== $PROGRAM (last 7 days) ====="

    # re-evaluate programme-dependent variables
    case "$PROGRAM" in
      musiclife|musicangel|keepuco|musiclover|subtle_sensuality)
        program_path="$PROGRAM"
        ;;
      *)
        echo "Skipping unknown program: $PROGRAM"
        continue
        ;;
    esac

    run_for_current_program
  done
else
  run_for_current_program
fi

echo
log "Done."