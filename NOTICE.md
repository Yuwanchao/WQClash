# WQClash

WQClash (formerly Meridian) is distributed under GPL-3.0. See LICENSE. The compiled application bundles the following software and geographic data.

- [MetaCubeX/mihomo](https://github.com/MetaCubeX/mihomo), GPL-3.0. The helper bundles [v1.19.31 for arm64 (Apple Silicon)](https://github.com/MetaCubeX/mihomo/tree/v1.19.31), built with_gvisor. Retain the license and offer the corresponding sources, including any local modifications, on redistribution.
- [Yams 6.1.0](https://github.com/jpsim/Yams/tree/6.1.0) and its bundled LibYAML, MIT. See License-Yams.txt. The local package includes upstream Sources with the test target omitted.
- The mihomo rule data files Country.mmdb, geoip.dat and geosite.dat were copied from the local Clash Verge Rev resources. See Scripts/prepare-core.sh for exact input hashes. The map renderer does not rely on these databases.
- Made with [Natural Earth](https://www.naturalearthdata.com/). Public domain [1:50m land](https://www.naturalearthdata.com/downloads/50m-physical-vectors/50m-land/) and [admin 0 land boundaries](https://www.naturalearthdata.com/downloads/50m-cultural-vectors/50m-admin-0-boundary-lines-2/), from [natural-earth-vector v5.1.2](https://github.com/nvkelso/natural-earth-vector/tree/v5.1.2/geojson). Rounded coordinates and omitted attributes for the local map.
- [Natural Earth 1:10m Populated Places](https://www.naturalearthdata.com/downloads/10m-cultural-vectors/10m-populated-places/) v5.1.2 supplies the additional city reference coordinates in NodeGeography.swift. The values are rounded to two decimals. The source data is [public domain](https://www.naturalearthdata.com/about/terms-of-use/).
