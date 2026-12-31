import { column } from "../shared/column.js";

// Discover. `page.sections` has the sections that show now, in the order set in Edit Layout: "hero", "sources", "following",
// "favorites", "popular", "commented", "airingAnime", "airingSeries", "douban", "nowPlaying", "onTheAir", "upcoming", "trending",
// "collections", "animation", "people", "networks", "genres", "rankings", "companies", "foot".
// To change a section, answer with something else for its name:
//   column(page, 30, name => name === "people" ? null : Section(name))
export default ({ page }) => column(page, 30);
