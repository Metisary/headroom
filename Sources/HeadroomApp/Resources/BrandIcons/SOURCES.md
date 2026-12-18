# Brand Icon Sources

Headroom bundles these marks to identify each provider.

- `claude-color.svg`: LobeHub static SVG icon package, `claude-color` icon. LobeHub lists the official site as `https://claude.ai`.
- `codex-color.svg`: LobeHub static SVG icon package, `codex-color` icon. LobeHub lists the official site as `https://openai.com/codex`.
- `grok-light.svg` / `grok-dark.svg`: LobeHub static SVG icon package, monochrome `grok` icon (`fill="currentColor"`), rendered here with an explicit near-black fill for light surfaces and near-white for dark. LobeHub lists the official site as `https://x.ai`.
- `cursor-light.svg` / `cursor-dark.svg`: LobeHub static SVG icon package, monochrome `cursor` icon (`fill="currentColor"`), rendered here with an explicit near-black fill for light surfaces and near-white for dark. LobeHub lists the official site as `https://cursor.com`.
- `copilot-light.svg` / `copilot-dark.svg`: GitHub Primer Octicons 19.15.1 (MIT license, `https://github.com/primer/octicons`), `copilot-24` icon, paths unchanged, rendered with the same explicit light and dark fills as Grok and Cursor and trimmed to a `0 1.985 24 20.03` viewBox. The official site is `https://github.com/features/copilot`.
- `opencode-light.svg` / `opencode-dark.svg`: OpenCode's official brand files, `https://opencode.ai/brand/files/opencode-logo-transparent-light.svg` and `…-transparent-dark.svg` (linked from `https://opencode.ai/brand`; the same files are `services/site/public/brand/files/` in `https://github.com/anomalyco/opencode` at commit `85a043926abf98ca967a24b7c12c0aa6b7d81cd3`), retrieved 2026-11-12. Paths unchanged and already trimmed (the 240 × 300 artboard is all ink), rendered with the same explicit light and dark fills as Grok, Cursor and Copilot in place of OpenCode's `#1F1F1F` / `#EEEEEE`, and given a 19.2 × 24 intrinsic size. The inner block keeps OpenCode's own translucency (0.2 light, 0.28 dark), written as `opacity` rather than `fill-opacity` because AppKit's SVG renderer ignores `fill-opacity` and drew the block solid; for one unstroked path the two are the same.
- `antigravity-light.svg` / `antigravity-dark.svg`: LobeHub static SVG icon package `@lobehub/icons-static-svg` 1.102.0 (MIT license, `https://github.com/lobehub/lobe-icons`), monochrome `antigravity` icon (`https://unpkg.com/@lobehub/icons-static-svg@1.102.0/icons/antigravity.svg`, `fill="currentColor"`), retrieved 2026-11-16. Path unchanged, rendered with the same explicit light and dark fills as Grok, Cursor, Copilot and OpenCode, and trimmed to a `0 1 24 22.1087` viewBox.
- `muse-light.svg` / `muse-dark.svg`: LobeHub static SVG icon package `@lobehub/icons-static-svg` 1.102.0 (MIT license, `https://github.com/lobehub/lobe-icons`), monochrome `muse` icon, which LobeHub lists as "Muse (Meta)" (`https://unpkg.com/@lobehub/icons-static-svg@1.102.0/icons/muse.svg`, `fill="currentColor"`, byte-identical in 1.107.0), retrieved 2026-12-12. Path unchanged, rendered with the same explicit light and dark fills as Grok, Cursor, Copilot, OpenCode and Antigravity, and trimmed to a `0 3.869 24 16.262` viewBox.
- `muse-color.svg` and `antigravity-color.png` come from [LobeHub `@lobehub/icons-static-svg` 1.107.0](https://github.com/lobehub/lobe-icons) under the MIT license. [Muse](https://unpkg.com/@lobehub/icons-static-svg@1.107.0/icons/muse-color.svg) keeps its path and blue gradient. Its viewBox is `0 3.869 24 16.262`, the same as the monochrome mark. [Antigravity](https://unpkg.com/@lobehub/icons-static-svg@1.107.0/icons/antigravity-color.svg) uses Gaussian blur under a mask. AppKit drops the blur and steps the edges. To reproduce the PNG, render the SVG in Chromium on a transparent 1536 × 1536 canvas, trim the transparent edges to 1536 × 1415, then resize to 512 × 472.

The popover, Settings, iOS app and full-colour home widgets use the colour marks for Claude,
Codex, Muse and Antigravity. Grok, Cursor, GitHub Copilot and OpenCode use light and dark SVGs.
The Mac selects these by colour scheme. The asset catalog uses the dark luminosity appearance.
The menu bar, the Lock Screen and tinted or vibrant home widgets still use the monochrome Muse
and Antigravity vectors. The catalog keeps those pairs in `MuseLockScreenMark` and `AntigravityLockScreenMark`.

OA2 keeps each image trimmed to the bounds of its ink. `HeadroomBrandMark` sizes the larger
dimension at 13/15 of the slot before optical correction, preserves the aspect ratio and centres
the mark. `BrandMarkInkTests` checks the margins and aspect of every shipped SVG and PNG.

OpenAI's brand guidelines say to use OpenAI marks only when directly related to OpenAI services, to follow their style guides and usage terms, and not to imply endorsement. Headroom uses each provider mark only to identify the user's own usage source for that provider, never to imply endorsement.
