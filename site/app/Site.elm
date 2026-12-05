module Site exposing (config)

import BackendTask exposing (BackendTask)
import FatalError exposing (FatalError)
import Head
import SiteConfig exposing (SiteConfig)


config : SiteConfig
config =
    { canonicalUrl = "https://usaidfiles.net"
    , head = head
    }


{-| On every page. Viewport, theme colour, GA and the stylesheet are in
elm-pages.config.mjs (they must come before the page's own tags).
-}
head : BackendTask FatalError (List Head.Tag)
head =
    BackendTask.succeed []
