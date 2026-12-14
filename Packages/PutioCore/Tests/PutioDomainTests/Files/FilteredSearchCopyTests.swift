import PutioDomain
import Testing

@Test(arguments: [
  (PutioFileSearchFilter.all, nil as String?),
  (.folders, "No matching folders"),
  (.videos, "No matching videos"),
  (.audio, "No matching audio"),
  (.images, "No matching images"),
  (.documents, "No matching documents"),
  (.subtitles, "No matching subtitles"),
])
func filteredEmptySearchNamesOnlyTheSelectedType(filter: PutioFileSearchFilter, title: String?) {
  #expect(PutioSearchResultPresentation.filteredEmptyTitle(filter) == title)
}
