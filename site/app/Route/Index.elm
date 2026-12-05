module Route.Index exposing (ActionData, Data, Model, Msg, route)

{-| / : the interactive explorer (dashboard, search, graph, matrix, lanes,
money, flow, findings, leads, who-talks-to-whom). It stays hash-routed
(/#/docs?q=…, /#/graph?…), so every old link keeps working; the explorer
itself lives in Shared so it survives visits to the pre-rendered pages.
-}

import BackendTask exposing (BackendTask)
import Effect exposing (Effect)
import Explorer
import FatalError exposing (FatalError)
import Head
import Html exposing (..)
import Html.Attributes exposing (..)
import Json.Encode as E
import Pages.PageUrl
import PagesMsg exposing (PagesMsg)
import RouteBuilder exposing (App, StatefulRoute)
import Shared
import Url
import UrlPath exposing (UrlPath)
import View exposing (View)


type alias Model =
    {}


type Msg
    = Start
    | FromExplorer Explorer.Msg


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
    ( {}, Effect.dispatch Start )


update : App Data ActionData RouteParams -> Shared.Model -> Msg -> Model -> ( Model, Effect Msg, Maybe Shared.Msg )
update app _ msg model =
    case msg of
        Start ->
            ( model
            , Effect.none
            , app.url
                |> Maybe.map Pages.PageUrl.toUrl
                |> Maybe.map Shared.Boot
            )

        FromExplorer m ->
            ( model, Effect.none, Just (Shared.ExplorerMsg m) )


view : App Data ActionData RouteParams -> Shared.Model -> Model -> View (PagesMsg Msg)
view _ shared _ =
    let
        doc =
            Explorer.view shared.explorer
    in
    { title = "The USAID Files · Search 459 Released Internal Documents"
    , body =
        noscript_
            :: List.map (Html.map (FromExplorer >> PagesMsg.fromMsg)) doc.body
    }


{-| For readers and crawlers without JavaScript: the pre-rendered pages.
-}
noscript_ : Html msg
noscript_ =
    node "noscript"
        []
        [ h1 [] [ text "USAID Files Explorer" ]
        , p []
            [ text "This explorer needs JavaScript. AI agents and scripts: read "
            , a [ href "/llms.txt" ] [ text "llms.txt" ]
            , text " for the data files ("
            , a [ href "/data/docs.json" ] [ text "docs.json" ]
            , text ", "
            , a [ href "/data/entities.json" ] [ text "entities.json" ]
            , text ", "
            , a [ href "/data/contexts.json" ] [ text "contexts.json" ]
            , text ", "
            , a [ href "/data/texts.json" ] [ text "texts.json" ]
            , text ") and the URL scheme."
            ]
        , p []
            [ text "Every released document has a static page with its extracted text. "
            , a [ href "/docs/" ] [ text "Browse all documents" ]
            , text ", "
            , a [ href "/docs/#people" ] [ text "people" ]
            , text ", and "
            , a [ href "/docs/#organizations" ] [ text "organizations" ]
            , text "."
            ]
        ]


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
