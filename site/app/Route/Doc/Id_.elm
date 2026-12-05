module Route.Doc.Id_ exposing (ActionData, Data, Model, Msg, route)

{-| /doc/<id>/: one released document, rendered by the explorer's reader
(PDocs.viewDoc) with its full text in the HTML.
-}

import BackendTask exposing (BackendTask)
import Dict
import Effect exposing (Effect)
import Explorer
import ExplorerPage
import FatalError exposing (FatalError)
import Head
import PageData
import PagesMsg exposing (PagesMsg)
import RouteBuilder exposing (App, StatefulRoute)
import Shared
import Snapshot
import Types
import UrlPath exposing (UrlPath)
import View exposing (View)


type alias Model =
    Explorer.Model


type alias Msg =
    Explorer.Msg


type alias RouteParams =
    { id : String }


type alias Data =
    ExplorerPage.Data


type alias ActionData =
    {}


route : StatefulRoute RouteParams Data ActionData Model Msg
route =
    RouteBuilder.preRender
        { head = head
        , pages = pages
        , data = data
        }
        |> RouteBuilder.buildWithLocalState
            { view = view
            , init = init
            , update = update
            , subscriptions = subscriptions
            }


pages : BackendTask FatalError (List RouteParams)
pages =
    PageData.pages |> BackendTask.map (.docs >> List.map (\( id, _ ) -> { id = id }))


data : RouteParams -> BackendTask FatalError Data
data { id } =
    BackendTask.map3
        (\allPages explorer text ->
            case ( Dict.get id (Dict.fromList allPages.docs), Snapshot.forDoc explorer id ) of
                ( Just meta, Just snap ) ->
                    BackendTask.succeed
                        { title = meta.title
                        , path = meta.path
                        , route = Types.DocR id
                        , meta = meta
                        , snapshot = { snap | texts = Dict.singleton id text }
                        }

                _ ->
                    BackendTask.fail (FatalError.fromString ("No document " ++ id))
        )
        PageData.pages
        PageData.explorer
        (PageData.docText id)
        |> BackendTask.andThen identity


head : App Data ActionData RouteParams -> List Head.Tag
head app =
    PageData.head app.data.meta


init : App Data ActionData RouteParams -> Shared.Model -> ( Model, Effect Msg )
init app shared =
    ExplorerPage.init app.data shared


update : App Data ActionData RouteParams -> Shared.Model -> Msg -> Model -> ( Model, Effect Msg )
update _ _ msg model =
    ExplorerPage.update msg model


subscriptions : RouteParams -> UrlPath -> Shared.Model -> Model -> Sub Msg
subscriptions _ _ _ model =
    ExplorerPage.subscriptions model


view : App Data ActionData RouteParams -> Shared.Model -> Model -> View (PagesMsg Msg)
view app _ model =
    ExplorerPage.view app.data.title model |> View.map PagesMsg.fromMsg
