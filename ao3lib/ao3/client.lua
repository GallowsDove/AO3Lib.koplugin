local Executor = require("ao3lib.ao3.client.executor")
local Client = {}

-- Register the public API without loading endpoint implementations or parsers.
-- The optional third argument names the required table in a successful response.
local function register(group, name, payload)
    Client[name] = Executor.bind(Client, "ao3lib.ao3.client." .. group, name, payload)
end

register("account", "requestAO3Token")
register("account", "startLoggedInSession")
register("account", "endLoggedInSession")
register("account", "getSessionStatus")
register("account", "getFavoriteTags", "tags")
register("account", "getFavoriteTagState")
register("account", "setFavoriteTag")
register("account", "getMutedUsers", "users")
register("account", "getAccountHighlights")
register("account", "setMutedUser")
register("account", "getAccountPseudID")

register("works", "getWorkMetadata", "work_metadata")
register("works", "downloadEpub")
register("works", "searchByParameters", "works")
register("works", "searchByTag", "result_works")
register("works", "searchForTags", "result_tags")
register("works", "getWorksFromSeries", "works")
register("works", "kudosWork")
register("works", "getHiddenTags", "tags")
register("works", "getComments", "comments")
register("works", "commentOnWork")
register("works", "markForLaterWork")

register("collections", "getWorksFromCollection", "works")
register("collections", "getBookmarksFromCollection", "works")
register("collections", "getCollectionInfo", "collection")
register("collections", "searchForCollections", "collections")

register("users", "getWorksFromUserPage", "works")
register("users", "getWorksFromAccountHistory", "works")
register("users", "getUserSeries", "series")
register("users", "getUserCollections", "collections")
register("users", "getUserData", "user_data")
register("users", "getUserPseuds", "pseuds")
register("users", "searchForUsers", "result_users")

register("subscriptions", "setSubscription")
register("subscriptions", "setWorkSubscription")
register("subscriptions", "getSubscriptionTarget")
register("subscriptions", "getSubscriptions", "subscriptions")
register("subscriptions", "deleteSubscription")

register("bookmarks", "getWorkBookmarks", "bookmarks")
register("bookmarks", "getSeriesBookmarks", "bookmarks")
register("bookmarks", "getUsersWorkBookmark", "bookmark_data")
register("bookmarks", "getUsersSeriesBookmark", "bookmark_data")
register("bookmarks", "updateBookmark")
register("bookmarks", "deleteBookmark")

return Client
