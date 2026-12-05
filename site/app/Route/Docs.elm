module Route.Docs exposing (ActionData, Data, Model, Msg, route)

{-| /docs/: every document, person and organization page, as one plain list
a crawler (or a reader without JavaScript) can follow. The list is frozen:
rendered at build time and adopted as-is in the browser, so its data is not
shipped to the client.
-}

import BackendTask exposing (BackendTask)
import BackendTask.File
import Data
import Dict
import FatalError exposing (FatalError)
import Head
import Html
import PageData
import PagesMsg exposing (PagesMsg)
import Effect exposing (Effect)
import Ports
import RouteBuilder exposing (App, StatefulRoute)
import Shared
import StaticPages
import View exposing (View)


type alias Model =
    {}


type alias Msg =
    ()


type alias RouteParams =
    {}


type alias Data =
    { meta : PageData.Meta
    , docCount : Int
    , pageCount : Int
    , wordCount : Int
    , docs : List StaticPages.DocRow
    , people : List PageData.IndexEntry
    , orgs : List PageData.IndexEntry
    }


type alias ActionData =
    {}


route : StatefulRoute RouteParams Data ActionData Model Msg
route =
    RouteBuilder.single
        { head = head
        , data = data
        }
        |> RouteBuilder.buildWithLocalState
            { view = view
            , init = \_ _ -> ( {}, Effect.fromCmd (Ports.pageView { path = "/docs/", title = title }) )
            , update = \_ _ _ model -> ( model, Effect.none )
            , subscriptions = \_ _ _ _ -> Sub.none
            }


title : String
title =
    "All documents · The USAID Files"


data : BackendTask FatalError Data
data =
    BackendTask.map2
        (\pages docs ->
            let
                byId =
                    Dict.fromList (List.map (\d -> ( d.id, d )) docs)

                ix =
                    pages.index
            in
            { meta = ix.meta
            , docCount = ix.docCount
            , pageCount = ix.pageCount
            , wordCount = ix.wordCount
            , docs =
                ix.docOrder
                    |> List.filterMap (\id -> Dict.get id byId)
                    |> List.map (\d -> { id = d.id, date = d.date, type_ = d.type_, title = d.title, pages = d.pages })
            , people = ix.people
            , orgs = ix.orgs
            }
        )
        PageData.pages
        (BackendTask.File.jsonFile Data.docsDecoder "public/data/docs.json" |> BackendTask.allowFatal)


head : App Data ActionData RouteParams -> List Head.Tag
head app =
    PageData.head app.data.meta


view : App Data ActionData RouteParams -> Shared.Model -> Model -> View (PagesMsg Msg)
view app _ _ =
    { title = title
    , body =
        [ View.freeze (Html.div [] (StaticPages.chrome (StaticPages.docsIndex (indexOf app.data)))) ]
    }


indexOf : Data -> { docCount : Int, pageCount : Int, wordCount : Int, docs : List StaticPages.DocRow, people : List PageData.IndexEntry, orgs : List PageData.IndexEntry }
indexOf d =
    { docCount = d.docCount, pageCount = d.pageCount, wordCount = d.wordCount, docs = d.docs, people = d.people, orgs = d.orgs }
