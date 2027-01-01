package geodata

// VergeSite returns one list of the site database as it is in the file. See router.NewVergeMatcher.
var VergeSite func(list string) ([]byte, error)
