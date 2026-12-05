module Shared exposing (Data, Model, Msg(..), SharedMsg(..), template)

{-| Keeps the explorer alive across page changes. The explorer's pages (/,
/docs/ and every path of Route.SPLAT__: /graph/, /network/meta/usaid/, …) all
show this one copy, so its data (about 10 MB of JSON) and state survive moving
between them, a visit to a pre-rendered document page, and the trip back.
-}

import BackendTask exposing (BackendTask)
import Effect exposing (Effect)
import Explorer
import FatalError exposing (FatalError)
import Html exposing (Html)
import Json.Decode as D
import Json.Encode as E
import Pages.Flags
import Pages.PageUrl exposing (PageUrl)
import Ports
import Route exposing (Route)
import SharedTemplate exposing (SharedTemplate)
import Types
import Url exposing (Url)
import UrlPath exposing (UrlPath)
import View exposing (View)


template : SharedTemplate Msg Model Data msg
template =
    { init = init
    , update = update
    , view = view
    , data = data
    , subscriptions = subscriptions
    , onPageChange = Just PageChanged
    }


type Msg
    = SharedMsg SharedMsg
    | ExplorerMsg Explorer.Msg
    | Boot Url
    | LocationChanged String
    | Navigate String
    | PageChanged { path : UrlPath, query : Maybe String, fragment : Maybe String }


type alias Data =
    ()


type SharedMsg
    = NoOp


{-| `onExplorer`: the page showing is one of the explorer's.
`fromElsewhere`: it was not, before the last page change (so coming back is
a new page view even if the URL is the one the explorer last showed).
`href`: the browser's URL as index.ts last reported it (elm-pages' PageUrl
drops the trailing slash and re-encodes the query).
-}
type alias Model =
    { notes : D.Value
    , explorer : Explorer.Model
    , booted : Bool
    , onExplorer : Bool
    , fromElsewhere : Bool
    , href : Maybe Url
    }


init :
    Pages.Flags.Flags
    ->
        Maybe
            { path :
                { path : UrlPath
                , query : Maybe String
                , fragment : Maybe String
                }
            , metadata : route
            , pageUrl : Maybe PageUrl
            }
    -> ( Model, Effect Msg )
init flags maybePagePath =
    let
        ( notes, href ) =
            case flags of
                Pages.Flags.BrowserFlags v ->
                    ( D.decodeValue (D.field "notes" D.value) v |> Result.withDefault v
                    , D.decodeValue (D.field "href" D.string) v |> Result.toMaybe |> Maybe.andThen Url.fromString
                    )

                Pages.Flags.PreRenderFlags ->
                    ( E.null, Nothing )

        path =
            maybePagePath |> Maybe.map (.path >> .path) |> Maybe.withDefault []

        -- the pre-rendered HTML shows the right tab as current
        route =
            Types.parseSegments path (maybePagePath |> Maybe.andThen (.path >> .query) |> Maybe.withDefault "")
    in
    ( { notes = notes
      , explorer = Explorer.emptyModel notes route "/"
      , booted = False
      , onExplorer = Types.isExplorerPath path
      , fromElsewhere = False
      , href = href
      }
    , Effect.none
    )


update : Msg -> Model -> ( Model, Effect Msg )
update msg model =
    case msg of
        SharedMsg NoOp ->
            ( model, Effect.none )

        ExplorerMsg m ->
            withExplorer model (Explorer.update m model.explorer)

        Boot url0 ->
            let
                -- PageUrl.toUrl gives a relative path ("graph", "" for /)
                url =
                    case model.href of
                        Just u ->
                            u

                        Nothing ->
                            { url0 | path = "/" ++ url0.path }
            in
            if not model.booted then
                withExplorer { model | booted = True, onExplorer = True, fromElsewhere = False } (Explorer.init model.notes url)

            else if model.fromElsewhere then
                withExplorer { model | onExplorer = True, fromElsewhere = False } (Explorer.reenter url model.explorer)

            else if Explorer.relHref url /= model.explorer.here then
                -- normally LocationChanged got here first
                withExplorer model (Explorer.onUrl url model.explorer)

            else
                ( model, Effect.none )

        LocationChanged href ->
            case Url.fromString href of
                Just url ->
                    if model.booted && Types.isExplorerPath (Types.pathSegments url.path) then
                        withExplorer { model | href = Just url } (Explorer.onUrl url model.explorer)

                    else
                        ( { model | href = Just url }, Effect.none )

                Nothing ->
                    ( model, Effect.none )

        Navigate href ->
            ( model, Effect.PushUrl href )

        PageChanged page ->
            let
                here =
                    Types.isExplorerPath page.path

                ex =
                    model.explorer
            in
            ( { model
                | onExplorer = here
                , fromElsewhere = not model.onExplorer
                , explorer = { ex | reporting = here }
              }
            , Effect.none
            )


{-| Run an explorer update, then perform the navigation it asked for. A
Replace that keeps the path (a search box, a filter) is a history.replaceState
of its own: elm-pages would fetch the page's data again for nothing. Every
other navigation goes through elm-pages, which starts a new page when the
path changes.
-}
withExplorer : Model -> ( Explorer.Model, Cmd Explorer.Msg ) -> ( Model, Effect Msg )
withExplorer model ( ex, cmd ) =
    let
        ( ex2, navs ) =
            Explorer.takeNav ex

        pathOf href =
            String.split "?" href |> List.head |> Maybe.withDefault href

        samePath href =
            model.booted && pathOf href == pathOf model.explorer.here

        perform req =
            case req of
                Types.Replace href ->
                    if samePath href then
                        Effect.fromCmd (Ports.replaceState href)

                    else
                        Effect.fromNav [ req ]

                _ ->
                    Effect.fromNav [ req ]
    in
    ( { model | explorer = ex2 }
    , Effect.batch (Effect.fromCmd (Cmd.map ExplorerMsg cmd) :: List.map perform navs)
    )


subscriptions : UrlPath -> Model -> Sub Msg
subscriptions path model =
    Sub.batch
        [ if Types.isExplorerPath path && model.booted then
            Explorer.subscriptions model.explorer |> Sub.map ExplorerMsg

          else
            -- other pages may save notes; keep this copy current
            Ports.notesChanged (ExplorerMsg << Types.NotesReplaced)
        , Ports.locationChanged LocationChanged
        , Ports.navigate Navigate
        ]


data : BackendTask FatalError Data
data =
    BackendTask.succeed ()


view :
    Data
    ->
        { path : UrlPath
        , route : Maybe Route
        }
    -> Model
    -> (Msg -> msg)
    -> View msg
    -> { body : List (Html msg), title : String }
view sharedData page model toMsg pageView =
    { body = pageView.body
    , title = pageView.title
    }
