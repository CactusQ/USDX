#!/bin/zsh
PY=~/.local/share/usdx_ai/UltraSinger/.venv/bin/python
cd ~/.local/share/usdx_ai/lyrics_sync_1210
M=$1
for x in "_NEW_USDB/Amy Winehouse - Tears Dry On Their Own/Amy Winehouse - Tears Dry On Their Own.txt|ojdbDYahiCQ" "_NEW_USDB/Michael Jackson - Beat It/Michael Jackson - Beat It.txt|oRdxUFDoQe0" "_NEW_USDB/Dolly Parton - Jolene/Dolly Parton - Jolene.txt|Ixrje2rXLMA" "_NEW_USDB/Garth Brooks - Friends In Low Places/Garth Brooks - Friends In Low Places.txt|eBdyGZ4wv60" "_NEW_USDB/KATSEYE - Gabriela/KATSEYE - Gabriela.txt|co-TFLbaZAE"; do
  nice -n 10 arch -arm64 $PY -u replace_audio.py "${x%%|*}" "${x##*|}" $M 2>&1 | grep -v Warning | tail -2
done
