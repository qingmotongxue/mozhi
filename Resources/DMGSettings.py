import os
import subprocess


files = [(defines["app"], "墨枝.app")]
symlinks = {"Applications": "/Applications"}
background = defines["background"]
window_rect = ((180, 140), (620, 350))
icon_size = 104
text_size = 13
icon_locations = {"墨枝.app": (177, 199), "Applications": (443, 199)}
format = "UDZO"


def create_hook(mount_point, _):
    bundle = os.path.join(mount_point, "墨枝.app")
    # Copying a bundle through Finder-aware filesystems can add this metadata.
    subprocess.run(["/usr/bin/xattr", "-dr", "com.apple.FinderInfo", bundle], stderr=subprocess.DEVNULL)
    subprocess.run(["/usr/bin/codesign", "--verify", "--strict", bundle], check=True)
