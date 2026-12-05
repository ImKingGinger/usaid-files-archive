port module Ports exposing (locationChanged, navigate, notesChanged, pageView, replaceState, saveNotes)

{-| JavaScript side: site/index.ts.
-}

import Json.Decode as D
import Json.Encode as E


port saveNotes : E.Value -> Cmd msg


{-| Notes changed outside Elm (an agent used the WebMCP tool, or another
page of the site saved them).
-}
port notesChanged : (D.Value -> msg) -> Sub msg


{-| One page view per page visited; index.ts forwards it to GA4. An empty
path means location.pathname.
-}
port pageView : { path : String, title : String } -> Cmd msg


{-| location.href after every URL change: pushState/replaceState (elm-pages
navigation, link clicks, `replaceState` below) and back/forward. elm-pages
starts a new page only when the path changes, so the explorer, which also
keeps its filters in the query string, follows the URL here.
-}
port locationChanged : (String -> msg) -> Sub msg


{-| history.replaceState for a change to the query string only (typing in a
search box): the same page, so elm-pages need not fetch its data again.
-}
port replaceState : String -> Cmd msg


{-| A URL to go to, from outside Elm (webmcp.js `show_in_explorer`).
-}
port navigate : (String -> msg) -> Sub msg
