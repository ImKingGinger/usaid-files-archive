module Shared exposing (Data, Model, Msg(..), SharedMsg(..), template)

{-| Keeps the hash-routed explorer (Route.Index, on /) alive across page
changes: its data (about 10 MB of JSON) and state survive a visit to a
pre-rendered document page and the trip back.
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
    | HashChanged String
    | PageChanged { path : UrlPath, query : Maybe String, fragment : Maybe String }


type alias Data =
    ()


type SharedMsg
    = NoOp


type alias Model =
    { notes : D.Value
    , explorer : Explorer.Model
    , booted : Bool
    , onRoot : Bool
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
        notes =
            case flags of
                Pages.Flags.BrowserFlags v ->
                    v

                Pages.Flags.PreRenderFlags ->
                    E.null
    in
    ( { notes = notes
      , explorer = Explorer.emptyModel notes Types.TerminalR "/"
      , booted = False
      , onRoot =
            maybePagePath
                |> Maybe.map (\p -> p.path.path == [])
                |> Maybe.withDefault False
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
                -- PageUrl.toUrl gives "" for the root path
                url =
                    if url0.path == "" then
                        { url0 | path = "/" }

                    else
                        url0
            in
            if model.booted then
                withExplorer { model | onRoot = True } (Explorer.reenter url model.explorer)

            else
                withExplorer { model | booted = True, onRoot = True } (Explorer.init model.notes url)

        HashChanged href ->
            case Url.fromString href of
                Just url ->
                    if model.onRoot && model.booted then
                        withExplorer model (Explorer.onUrl url model.explorer)

                    else
                        ( model, Effect.none )

                Nothing ->
                    ( model, Effect.none )

        PageChanged page ->
            let
                root =
                    page.path == []

                ex =
                    model.explorer
            in
            ( { model | onRoot = root, explorer = { ex | reporting = root } }, Effect.none )


{-| Run an explorer update, then perform the navigation it asked for. A hash
change on / is a new explorer page but not a new elm-pages page, so the
explorer hears about it here rather than from elm-pages.
-}
withExplorer : Model -> ( Explorer.Model, Cmd Explorer.Msg ) -> ( Model, Effect Msg )
withExplorer model ( ex, cmd ) =
    let
        ( ex2, navs ) =
            Explorer.takeNav ex

        hashUrl req =
            case req of
                Types.Push href ->
                    sameDocument href

                Types.Replace href ->
                    sameDocument href

                _ ->
                    Nothing

        sameDocument href =
            if model.onRoot && String.startsWith "/#/" href then
                Url.fromString ("https://usaidfiles.net" ++ href)

            else
                Nothing

        step req ( m, effs ) =
            case hashUrl req of
                Just url ->
                    let
                        ( m2, eff ) =
                            withExplorer m (Explorer.onUrl url m.explorer)
                    in
                    ( m2, eff :: effs )

                Nothing ->
                    ( m, effs )

        ( final, followUps ) =
            List.foldl step ( { model | explorer = ex2 }, [] ) navs
    in
    ( final
    , Effect.batch
        (Effect.fromCmd (Cmd.map ExplorerMsg cmd)
            :: Effect.fromNav navs
            :: List.reverse followUps
        )
    )


subscriptions : UrlPath -> Model -> Sub Msg
subscriptions path model =
    if path == [] && model.booted then
        Sub.batch
            [ Explorer.subscriptions model.explorer |> Sub.map ExplorerMsg
            , Ports.hashChanged HashChanged
            ]

    else
        -- other pages may save notes; keep this copy current
        Ports.notesChanged (ExplorerMsg << Types.NotesReplaced)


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
