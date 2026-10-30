# Young Serif source

Young Serif Regular is bundled from Google Fonts, not downloaded at runtime.

- Repository: https://github.com/google/fonts
- Source commit: `447b80922b0da6c69353c337337590dd8e24217a`
- Font: `ofl/youngserif/YoungSerif-Regular.ttf`
- Font SHA-256: `42bb2602364b28569fdce5eeb6ab3d81cf8090ba81b211f1229ed69f33155523`
- License: `ofl/youngserif/OFL.txt`, bundled as `YoungSerif-OFL.txt`
- Bundled license SHA-256: `39f676ae87250f747d2bb5d4bbde83d575b79922037ab1cdaa2abc70508d1114` (upstream trailing spaces removed; license text unchanged).
- Upstream license SHA-256: `737d8d343b674c6894f373de71a044b6782c130f2aebf180933d63ddf7a3dc19`

Flutter loads `assets/fonts/YoungSerif-Regular.ttf`; UIKit registers that same file from App.framework's flutter_assets bundle and Android loads it from flutter_assets. All three use these exact bytes. Native PostScript lookup remains `YoungSerif-Regular`. Board comparison renders use the same file. No separate native font copy or system-font fallback is introduced.
