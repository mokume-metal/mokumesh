# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
#
# dmg を開いたときの見た目。dmgbuild が読む。アイコンの位置は background.swift の矢印と揃える。
import os.path
import unicodedata

app = defines["app"]  # noqa: F821 (dmgbuild が渡す)
applications = "アプリケーション"

files = [app]
symlinks = {applications: "/Applications"}
background = defines["background"]  # noqa: F821

window_rect = ((200, 140), (640, 440))
icon_size = 128
text_size = 14
icon_locations = {
    os.path.basename(app): (170, 210),
    # HFS+ は「プ」を「フ」と「゜」に分けて記録する。同じ綴りで書かないと、Finder が位置を見つけられない
    unicodedata.normalize("NFD", applications): (470, 210),
}
