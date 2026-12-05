module Route.SPLAT__ exposing (ActionData, Data, Model, Msg, route)

{-| Every other explorer page: /graph/, /matrix/, /timeline/, /flow/,
/findings/, /leads/, /people/, /orgs/, /money/, /network/, the org pairs
(/network/<org>/<org>/) and person pairs (/between/<person>/<person>/) that
exist in the data, and /people/<id>/ for someone without a researched profile.
Which pages exist, and their head tags, come from site/gen/views.json
(scripts/page_index.py).

The pages are light: head tags, the explorer's frame and a <noscript>. The
explorer kept in Shared renders the page once its data has loaded, from the
URL; options and filters are in the query string (/graph/?org=meta).

One more page, /404/, becomes dist/404.html (site/build.sh), which GitHub
Pages serves for any path it has no file for. It is a page of this route, so
every URL this route matches boots there as the explorer and shows the right
view (a pair that is not pre-rendered) or the explorer's "Not found".
-}

import BackendTask exposing (BackendTask)
import BackendTask.Custom
import Effect exposing (Effect)
import Explorer
import ExplorerShell
import FatalError exposing (FatalError)
import Head
import Html exposing (..)
import Json.Decode as D
import Json.Encode as E
import PageData
import PagesMsg exposing (PagesMsg)
import RouteBuilder exposing (App, StatefulRoute)
import Shared
import View exposing (View)


type alias Model =
    {}


type alias Msg =
    ExplorerShell.Msg


type alias RouteParams =
    { splat : List String }


{-| `meta` is only read by `head`, so it is not shipped to the browser.
-}
type alias Data =
    { title : String
    , heading : String
    , fallback : Bool
    , meta : PageData.Meta
    }


type alias ActionData =
    {}


route : StatefulRoute RouteParams Data ActionData Model Msg
route =
    RouteBuilder.preRender
        { head = head
        , pages = pages
        , data = data
        }
        |> RouteBuilder.buildWithSharedState
            { view = view
            , init = \_ _ -> ExplorerShell.init
            , update = \app _ msg model -> ExplorerShell.update app.url msg model
            , subscriptions = \_ _ _ _ -> Sub.none
            }


pages : BackendTask FatalError (List RouteParams)
pages =
    BackendTask.Custom.run "viewPaths" E.null (D.list (D.list D.string))
        |> BackendTask.allowFatal
        |> BackendTask.map (List.map (\segs -> { splat = segs }))


data : RouteParams -> BackendTask FatalError Data
data { splat } =
    let
        key =
            String.join "/" splat
    in
    BackendTask.Custom.run "viewMeta" (E.string key) (D.nullable PageData.metaDecoder)
        |> BackendTask.allowFatal
        |> BackendTask.andThen
            (\found ->
                case found of
                    Just meta ->
                        BackendTask.succeed
                            { title = meta.title
                            , heading = String.replace " · The USAID Files" "" meta.title
                            , fallback = key == "404"
                            , meta = meta
                            }

                    Nothing ->
                        BackendTask.fail (FatalError.fromString ("No explorer page " ++ key ++ " in gen/views.json"))
            )


head : App Data ActionData RouteParams -> List Head.Tag
head app =
    PageData.head app.data.meta


view : App Data ActionData RouteParams -> Shared.Model -> Model -> View (PagesMsg Msg)
view app shared _ =
    { title =
        if app.data.fallback then
            Explorer.documentTitle shared.explorer

        else
            app.data.title
    , body =
        ExplorerShell.noscript
            (h1 [] [ text app.data.heading ]
                :: (if app.data.fallback then
                        [ p [] [ text "Nothing in the USAID Files archive is published at this address." ] ]

                    else
                        []
                   )
            )
            :: ExplorerShell.view shared
    }
