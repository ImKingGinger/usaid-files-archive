module ExplorerPage exposing (Data, init, subscriptions, update, view)

{-| The pre-rendered routes (/doc/, /person/, /org/) are the explorer's own
pages, run over a Snapshot of the data instead of the whole archive. This is
the glue every such route shares.
-}

import Effect exposing (Effect)
import Explorer
import PageData
import Shared
import Snapshot exposing (Snapshot)
import Types exposing (Route)
import View exposing (View)


{-| `meta` is only read by `head`, so elm-pages can leave it out of the
data it ships to the browser; `title` is the unique <title> for the view.
-}
type alias Data =
    { title : String
    , path : String
    , route : Route
    , meta : PageData.Meta
    , snapshot : Snapshot
    }


init : Data -> Shared.Model -> ( Explorer.Model, Effect Explorer.Msg )
init data shared =
    Snapshot.toModel shared.notes data.route data.path data.snapshot
        -- a document opened from a search in the explorer keeps its highlight
        |> (\m -> { m | highlight = shared.explorer.highlight })
        |> Explorer.initPage
        |> withNav


update : Explorer.Msg -> Explorer.Model -> ( Explorer.Model, Effect Explorer.Msg )
update msg model =
    Explorer.update msg model |> withNav


withNav : ( Explorer.Model, Cmd Explorer.Msg ) -> ( Explorer.Model, Effect Explorer.Msg )
withNav ( model, cmd ) =
    let
        ( m2, navs ) =
            Explorer.takeNav model
    in
    ( m2, Effect.batch [ Effect.fromCmd cmd, Effect.fromNav navs ] )


subscriptions : Explorer.Model -> Sub Explorer.Msg
subscriptions =
    Explorer.subscriptions


view : String -> Explorer.Model -> View Explorer.Msg
view title model =
    { title = title, body = (Explorer.view model).body }
