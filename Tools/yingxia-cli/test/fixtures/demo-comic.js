// A small offline Venera source for the CLI tests: every call answers locally, so `check` needs no network.
class DemoComic extends ComicSource {
    name = "Demo Comics"
    key = "democomic"
    version = "1.0.0"
    minAppVersion = "1.0.0"
    url = ""
    explore = [
        { title: "Latest", type: "multiPartPage", load: () => [
            { title: "New", comics: [{ id: "c1", title: "Comic One", cover: "data:image/png;base64,iVBORw0KGgo=" }] }
        ] }
    ]
    category = { title: "Genres", parts: [{ name: "genre", itemType: "category", categories: ["Action"], categoryParams: ["1"] }] }
    categoryComics = {
        load: (name, param, options, page) => ({ comics: [{ id: "c1", title: "Comic One", cover: "data:image/png;base64,iVBORw0KGgo=" }], maxPage: 1 })
    }
    comic = {
        loadInfo: (id) => ({ title: "Comic One", cover: "data:image/png;base64,iVBORw0KGgo=", chapters: { "e1": "Chapter 1" } }),
        loadEp: (comicId, epId) => {
            if (epId !== "e1") throw new Error("no chapter " + epId)
            return { images: ["__IMAGE_URL__"] }
        }
    }
    settings = { quality: { title: "Quality", type: "select", options: [{ value: "high", text: "High" }, { value: "low", text: "Low" }], default: "high" } }
    translation = { en_US: { Latest: "Latest" } }
}
