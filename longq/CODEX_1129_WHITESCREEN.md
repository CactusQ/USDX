# 2026-11-29 post-score white screen
The promoted build loaded older Deluxe/Blue assets with Top5 sections. The missing HighScores background fell back to white and its labels were empty.
Commits c97a97f0 and 1bfb7881 load the legacy background and score layout and translate its labels using the current language files.
The live log is ~/Library/Logs/UltraStarDeluxe2026.2.0/Error.log. Terminal render exceptions now go there, and self-tests use separate logs.
The control run found 256 of 256 samples white. The signed promoted build passed four hidden runs across 389 post-score frames, including a direct return with no scores.
