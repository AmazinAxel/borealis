# wallpaper-optimize

Converts wallpapers into the format Flurry loads fastest, so changing wallpaper (**Mod + I**) is instant.

```fish
wallpaper-optimize ~/Wallpapers/*
```

Each image is rewritten in place as a JPEG just large enough to cover your screen. Images are never scaled up. A PNG or WebP is replaced by a `.jpg` of the same name (skipped if that file already exists). Set your largest screen size:

```nix
borealis.wallpaperOptimize.size = { width = 2560; height = 1440; };
```

Only JPEG, PNG and WebP files are read; anything else is skipped.
