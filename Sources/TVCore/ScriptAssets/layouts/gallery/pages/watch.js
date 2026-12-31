// A video's page, under its player: the episodes come right after the name.
export default ({ page }) => VStack({ spacing: 20 }, Heading(), Episodes(), Actions(), Overview(), Related());
