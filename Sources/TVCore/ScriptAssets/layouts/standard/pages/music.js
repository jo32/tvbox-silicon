import { column } from "../shared/column.js";

// The Music tab. `page.sections`: "continue", "library", "popular", "source", "recent", "videos" in the order set in Edit Layout, "foot".
// Each keeps its own room below it.
export default ({ page }) => column(page, 2);
