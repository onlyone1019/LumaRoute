# Service check icons

LumaRoute bundles a subset of SVGs under `Sources/LumaRouteCore/Resources/ServiceIcons`. The marks identify third-party services being checked. Trademarks belong to their respective owners. No affiliation or endorsement is implied.

| Local SVG (check-*.svg) | Upstream artwork | Attribution and license |
| --- | --- | --- |
| openai, anthropic, claude, gemini, muse, studio | openai, anthropic, claude-color, gemini-color, muse-color, aistudio from [@lobehub/icons-static-svg 1.107.0](https://www.npmjs.com/package/@lobehub/icons-static-svg/v/1.107.0) | [LobeHub](https://github.com/lobehub/lobe-icons), MIT, see [LobeIcons-LICENSE](LobeIcons-LICENSE) |
| netflix, bilibili | netflix, bilibili from [Simple Icons 16.41.0](https://www.npmjs.com/package/simple-icons/v/16.41.0) | [Simple Icons contributors](https://github.com/simple-icons/simple-icons), [CC0 1.0](ServiceIcons-CC0.md), see [disclaimer](https://github.com/simple-icons/simple-icons/blob/develop/DISCLAIMER.md) |
| tiktok, youtube, spotify | tiktok-icon, youtube-icon, spotify-icon from [@iconify-json/logos 1.2.21](https://www.npmjs.com/package/@iconify-json/logos/v/1.2.21) | [SVG Logos by Gil Barbara](https://github.com/gilbarbara/logos), [CC0 1.0](ServiceIcons-CC0.md) |
| disney, prime | disney-plus-logo-solid, amazon-prime-video-logo-1-solid from [@iconify-json/streamline-logos 1.2.0](https://www.npmjs.com/package/@iconify-json/streamline-logos/v/1.2.0) | [Logos free icons by Streamline](https://icon-sets.iconify.design/streamline-logos/), [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) |

The assets were extracted from the named packages. Changes include file names, standalone SVG containers, square viewports, conversion of elliptical arcs to cubic curves with svgpath 2.7.3 for native rendering, dimensions, removal of web layout styling and fill colors for service distinction and light/dark contrast. OpenAI artwork is used in two colors for ChatGPT Web and OpenAI API. Both Bilibili regions share one mark. The Bahamut Anime row uses the system playback symbol, not a supplied brand asset. No app icons are extracted from third-party app bundles.
