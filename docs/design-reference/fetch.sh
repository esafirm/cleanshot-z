#!/bin/sh
# Re-download the CleanShot X reference screenshots into img/.
# They are CleanShot's marketing images, so img/ stays out of git.
set -e
cd "$(dirname "$0")" && mkdir -p img && cd img
B='https://cleanshot.com/_ipx/f_png&q_90'
get() { curl -sfL -o "$1" "$2"; }
get all-in-one.png       "$B&s_1776x638/img/screenshots/all-in-one.png"
get history.png          "$B&s_1776x1000/img/screenshots/history.png"
get screen-recording.png "$B&s_1776x1000/img/features/screen-recording.png"
get color-picker.png     "$B&s_800x540/img/features/color-picker.png"
get quick_actions.png    "$B&s_800x540/img/features/quick_actions.png"
get drag_and_drop.png    "$B&s_800x540/img/features/drag_and_drop.png"
get crosshair.png        "https://cleanshot.com/_nuxt/show_crosshair.DtNIIjs1.png"
get magnifier.png        "https://cleanshot.com/_nuxt/show_magnifier.sWptdZBp.png"
get camera.png           "$B&s_1168x840/img/home/recording/camera.png"
get markup.png           "$B&s_760x760/img/home/annotate/markup.png"
for i in 1 2 3; do get "settings$i.png" "$B&s_729x594/img/features/settings$i.png"; done
