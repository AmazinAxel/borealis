# Font packages trimmed to the files used (their parents are 50-100M+ of variants), shared by the system
# (modules/desktop.nix), GTK (gtk.nix) and flurry's build-time font list (flurry.nix): one derivation each
pkgs: with pkgs; {
  iosevka-mono = runCommand "iosevka-nerd-font-mono" {} ''
    mkdir -p $out/share/fonts/truetype
    cp ${nerd-fonts.iosevka}/share/fonts/truetype/NerdFonts/Iosevka/IosevkaNerdFontMono-{Regular,Bold,Italic,BoldItalic}.ttf $out/share/fonts/truetype/
  '';
  # one variable ttc covers SC/TC/HK/JP/KR, drops the mono ttc
  noto-sans-cjk = runCommand "noto-sans-cjk" {} ''
    install -Dm444 -t $out/share/fonts/opentype ${noto-fonts-cjk-sans}/share/fonts/opentype/noto-cjk/NotoSansCJK-VF.otf.ttc
  '';
  # fancy-letter names (math alphanumerics), dingbats, misc symbols: ~1.2M of the 50M package
  noto-symbols = runCommand "noto-symbols" {} ''
    install -Dm444 -t $out/share/fonts/opentype ${noto-fonts}/share/fonts/noto/{NotoSansMath-Regular.otf,NotoSansSymbols2-Regular.otf,NotoSansSymbols.ttf}
  '';
  sora = runCommand "sora" { } "install -Dm444 -t $out/share/fonts/truetype ${./fonts}/Sora-*.ttf";
  # only the styles GTK draws with (the package is 97M of variants)
  ubuntu-sans-propo = runCommand "ubuntu-sans-nerd-font-propo" {} ''
    mkdir -p $out/share/fonts/truetype
    cp ${nerd-fonts.ubuntu-sans}/share/fonts/truetype/NerdFonts/UbuntuSans/UbuntuSansNerdFontPropo-{Regular,Medium,Bold,Italic,MediumItalic,BoldItalic}.ttf $out/share/fonts/truetype/
  '';
}
