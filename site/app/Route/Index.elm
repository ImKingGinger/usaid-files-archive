module Route.Index exposing (ActionData, Data, Model, Msg, route)

{-| / : the explorer's dashboard (the terminal). The explorer itself lives in
Shared, so it survives moving to its other pages (Route.SPLAT__, Route.Docs)
and visits to the pre-rendered ones. Old hash links (/#/graph?org=meta) land
here, and the explorer moves them to their path.
-}

import BackendTask exposing (BackendTask)
import Effect exposing (Effect)
import ExplorerShell
import FatalError exposing (FatalError)
import Head
import Html exposing (..)
import Html.Attributes exposing (..)
import Json.Encode as E
import PagesMsg exposing (PagesMsg)
import RouteBuilder exposing (App, StatefulRoute)
import Shared
import UrlPath exposing (UrlPath)
import View exposing (View)


type alias Model =
    {}


type alias Msg =
    ExplorerShell.Msg


type alias RouteParams =
    {}


type alias Data =
    {}


type alias ActionData =
    {}


route : StatefulRoute RouteParams Data ActionData Model Msg
route =
    RouteBuilder.single
        { head = head
        , data = BackendTask.succeed {}
        }
        |> RouteBuilder.buildWithSharedState
            { view = view
            , init = init
            , update = update
            , subscriptions = \_ _ _ _ -> Sub.none
            }


init : App Data ActionData RouteParams -> Shared.Model -> ( Model, Effect Msg )
init _ _ =
    ExplorerShell.init


update : App Data ActionData RouteParams -> Shared.Model -> Msg -> Model -> ( Model, Effect Msg, Maybe Shared.Msg )
update app _ msg model =
    ExplorerShell.update app.url msg model


view : App Data ActionData RouteParams -> Shared.Model -> Model -> View (PagesMsg Msg)
view _ shared _ =
    { title = "The USAID Files · Search 459 Released Internal Documents"
    , body = ExplorerShell.noscript [ h1 [] [ text "USAID Files Explorer" ] ] :: ExplorerShell.view shared
    }


head : App Data ActionData RouteParams -> List Head.Tag
head _ =
    let
        name n v =
            Head.metaName n (Head.raw v)

        prop n v =
            Head.metaProperty n (Head.raw v)

        img =
            "https://usaidfiles.net/og-image.png"
    in
    [ name "description" "Search the full text of 459 internal USAID emails, memos, chat logs and briefings released Nov–Dec 2026 (3,273 pages, OCR'd), plus people, orgs and timelines."
    , Head.nonLoadingNode "link" [ ( "rel", Head.raw "canonical" ), ( "href", Head.raw "https://usaidfiles.net/" ) ]
    , name "robots" "index,follow"
    , prop "og:type" "website"
    , prop "og:site_name" "USAID Files Explorer"
    , prop "og:title" "The USAID Files · Search 459 Released Internal Documents"
    , prop "og:description" "Full-text search across 459 released USAID emails, memos, chat logs and briefings (3,273 pages), with people, organizations and timelines."
    , prop "og:url" "https://usaidfiles.net/"
    , prop "og:image" img
    , prop "og:image:type" "image/png"
    , prop "og:image:width" "1200"
    , prop "og:image:height" "630"
    , prop "og:image:alt" "The USAID Files: search 459 released internal documents"
    , name "twitter:card" "summary_large_image"
    , name "twitter:title" "The USAID Files · Search 459 Released Internal Documents"
    , name "twitter:description" "Full-text search across 459 released USAID emails, memos, chat logs and briefings, with people, orgs and timelines."
    , name "twitter:image" img
    , name "twitter:image:alt" "The USAID Files: search 459 released internal documents"
    , Head.structuredData
        (E.object
            [ ( "@context", E.string "https://schema.org" )
            , ( "@type", E.string "Dataset" )
            , ( "name", E.string "The USAID Files (Batches 1–2)" )
            , ( "description", E.string "Full-text, OCR'd archive of 459 internal USAID emails, memos, chat logs, briefings and other records released on usaid.gov in November–December 2026, totaling 3,273 pages." )
            , ( "url", E.string "https://usaidfiles.net/" )
            , ( "sameAs", E.string "https://github.com/ImKingGinger/usaid-files-archive" )
            , ( "keywords", E.list E.string [ "USAID", "FOIA", "government documents", "open data" ] )
            , ( "isAccessibleForFree", E.bool True )
            , ( "license", E.string "https://www.usa.gov/government-works" )
            , ( "creator"
              , E.object
                    [ ( "@type", E.string "Organization" )
                    , ( "name", E.string "U.S. Agency for International Development (USAID)" )
                    , ( "url", E.string "https://www.usaid.gov" )
                    ]
              )
            , ( "publisher"
              , E.object
                    [ ( "@type", E.string "Organization" )
                    , ( "name", E.string "The USAID Files" )
                    , ( "url", E.string "https://usaidfiles.net/" )
                    ]
              )
            , ( "temporalCoverage", E.string "2013-04-25/2025-01-03" )
            , ( "distribution"
              , E.list identity
                    [ E.object
                        [ ( "@type", E.string "DataDownload" )
                        , ( "encodingFormat", E.string "application/json" )
                        , ( "contentUrl", E.string "https://usaidfiles.net/data/docs.json" )
                        ]
                    , E.object
                        [ ( "@type", E.string "DataDownload" )
                        , ( "encodingFormat", E.string "text/markdown" )
                        , ( "contentUrl", E.string "https://raw.githubusercontent.com/ImKingGinger/usaid-files-archive/main/usaid-files-corpus.md" )
                        ]
                    ]
              )
            ]
        )
    , Head.nonLoadingNode "link" [ ( "rel", Head.raw "alternate" ), ( "type", Head.raw "text/markdown" ), ( "title", Head.raw "Guide for AI agents" ), ( "href", Head.raw "/llms.txt" ) ]
    ]
