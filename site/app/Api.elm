module Api exposing (routes)

{-| Files that are not elm-pages pages: none. sitemap.xml, robots.txt and
llms.txt are files in public/ (the sitemap is written by
scripts/page_index.py from the same page lists the routes use), and
404.html is the explorer's /404/ page (Route.SPLAT__), moved into place by
site/build.sh.
-}

import ApiRoute exposing (ApiRoute)
import BackendTask exposing (BackendTask)
import FatalError exposing (FatalError)
import Html exposing (Html)
import Route exposing (Route)


routes :
    BackendTask FatalError (List Route)
    -> (Maybe { indent : Int, newLines : Bool } -> Html Never -> String)
    -> List (ApiRoute ApiRoute.Response)
routes _ _ =
    []
