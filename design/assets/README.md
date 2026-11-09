# Vault brand assets

Welcome artwork is generated using the built-in image generation tool from the user-approved Vault concept. It is a scene layer without text, logo, controls or operating-system chrome. The old Vizor Samurai character is not reused. The matching paper and night scenes preserve the same ronin, landscape and path. Both are lossless WebP with dimensions852 ×1846; conversion verifies every decoded RGBA pixel. The original concept screenshot is not bundled.

The scalable ronin mark is a vector reconstruction of the selected compact study, with clean masses, hat, face gap, robe, sword hilt and restrained dry-brush tips. The SVG is the export master; the matching Flutter CustomPainter is the runtime asset, requiring no SVG dependency or bitmap recoloring. Keep both representations in sync when the mark changes.

Newsreader72pt Regular is bundled unmodified from https://github.com/productiontype/Newsreader at cfcb4f7af0e5. Its OFL is in app/assets/fonts/licenses/OFL-Newsreader.txt. Geist and Geist Mono retain their existing bundled licenses. Comparison-only Fraunces and Instrument Serif are not shipped.

## Artwork prompts

### Paper scene

Use-case: precise-object-edit / production artwork extraction. Edit target is the provided approved Vault Welcome concept. Produce ONLY the background illustration as a portrait mobile artwork asset, same tall aspect ratio as reference. Preserve exactly the newly drawn ronin with traveling hat, loose robes, waist sash and sheathed sword on the lower-right rock, the pale displaced mountains and their water reflection at lower-left, mist, broad ink path, restrained cool-gray ink wash, off-white paper and broad upper negative space. Remove ALL UI elements: status bar/time/signal/wifi/battery, Vault logo and name, the Welcome headline, Create a wallet/Restore a wallet controls and home indicator. Fill those former areas seamlessly with the same pale paper or localized mist. No typography, no logo, no icons, no buttons, no frames. The ronin and landscape must retain their approved silhouettes and original positions and proportions. Do not invent new characters or turn the ronin into a hooded modern traveler. Do not reuse any Vizor Samurai character. Preserve large quiet upper reading area and enough gentle mist in the bottom 15 percent for live Flutter controls, without erasing the path. Full bleed opaque portrait artwork, no phone mockup.

### Night scene

Use-case: lighting-weather production dark-appearance adaptation. Edit this UI-free Vault background artwork, retaining EXACT composition, ronin identity/silhouette, traveling hat, robes, sash and sheathed sword, landscape, reflections, ink path and large empty upper area. Adapt only light and ink values for a refined dark appearance: very deep charcoal stone/paper #151B1D upper ground, restrained cool pale gray mist and softly lit mountains/water below, clearly readable ronin silhouette in muted gray ink with no colored glow. Preserve dry brush texture and East Asian ink-wash restraint; the hat and sheathed sword must stay recognizable. Keep top half quiet and dark for live pale text and leave lower15% soft and quiet for live controls. No typography, no logo, no UI, no frame, no additional subjects or decorations. Same tall portrait aspect ratio as reference. This is the matching night asset, not a newly composed scene.
