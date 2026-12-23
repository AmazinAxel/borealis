# wallpaper-optimize FILE...: rewrites wallpapers in place as what flurry loads fastest: a baseline JPEG, upright,
# just covering $W x $H (1920x1080; decoded straight into its shm buffer; progressive decode is
# 3-5x slower). Never upscales. Progressive -> baseline is lossless (jpegtran); anything resized or
# converted becomes a Lanczos-scaled (linear light) quality 95 4:4:4 JPEG.

tmp=
trap 'rm -f "$tmp"' EXIT # a killed run leaves no half-written copy behind
for f in "$@"; do
  case $f in -*) f=./$f ;; esac # a name starting with - is not read as an option
  [ -f "$f" ] || continue
  info=$(magick identify -format '%m %w %h %[interlace] %[orientation]\n' "${f}[0]" 2>/dev/null | head -n 1) || {
    echo "[Wallpaper] skipped (not an image): $f"
    continue
  }
  read -r fmt w h interlace orient <<<"$info"
  case ${f##*/} in ?*.*) out="${f%.*}.jpg" ;; *) out="$f.jpg" ;; esac # a dot in a folder name is no extension
  case "$f" in *.jpeg | *.JPG | *.JPEG) [ "$fmt" = JPEG ] && out="$f" ;; esac
  [ "$out" != "$f" ] && [ -e "$out" ] && { echo "[Wallpaper] skipped, $out exists: $f"; continue; }
  tmp="$f.optimizing"

  if [ "$w" -gt "$W" ] && [ "$h" -gt "$H" ] || [ "$fmt" != JPEG ] || { [ "$orient" != Undefined ] && [ "$orient" != TopLeft ]; }; then
    # "^": shrink only until one side meets the output, so it still covers it (flurry's cover fit)
    resize=()
    [ "$w" -gt "$W" ] && [ "$h" -gt "$H" ] && resize=(-colorspace RGB -filter Lanczos -resize "${W}x${H}^" -colorspace sRGB)
    magick "${f}[0]" -auto-orient "${resize[@]}" -background black -alpha remove -alpha off \
      -quality 95 -sampling-factor 4:4:4 -interlace none "jpeg:$tmp" || rm -f "$tmp"
  elif [ "$interlace" != None ]; then
    jpegtran -copy all -optimize "$f" >"$tmp" || rm -f "$tmp" # exits 2 on a corrupt file: under errexit that ended the whole run
  else
    continue
  fi

  if [ -s "$tmp" ]; then
    mv "$tmp" "$out"
    [ "$out" != "$f" ] && rm -f "$f"
    echo "[Wallpaper] optimized $f -> $(magick identify -format '%wx%h' "$out") baseline JPEG"
  else
    rm -f "$tmp"
    echo "[Wallpaper] failed, left as is: $f"
  fi
done
