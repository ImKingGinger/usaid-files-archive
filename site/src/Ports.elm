port module Ports exposing (hashChanged, notesChanged, pageView, saveNotes)

{-| JavaScript side: site/index.ts.
-}

import Json.Decode as D
import Json.Encode as E


port saveNotes : E.Value -> Cmd msg


{-| Notes changed outside Elm (an agent used the WebMCP tool, or another
page of the site saved them).
-}
port notesChanged : (D.Value -> msg) -> Sub msg


{-| One page view per page visited; index.ts forwards it to GA4.
-}
port pageView : { path : String, title : String } -> Cmd msg


{-| location.href after a hash-only change (link click, back/forward, webmcp
setting location.hash). elm-pages treats these as the same page, so the
explorer's hash router hears about them here.
-}
port hashChanged : (String -> msg) -> Sub msg
