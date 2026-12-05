module ExplorerShell exposing (Msg(..), init, noscript, update, view)

{-| What the routes that show the explorer kept in Shared have in common
(Route.Index, Route.Docs, Route.SPLAT__): they hold no state of their own;
on init they ask Shared to start the explorer (or point it at their URL), and
they forward its messages.
-}

import Effect exposing (Effect)
import Explorer
import Html exposing (..)
import Html.Attributes exposing (..)
import Pages.PageUrl exposing (PageUrl)
import PagesMsg exposing (PagesMsg)
import Shared
import Url exposing (Url)


type Msg
    = Start
    | FromExplorer Explorer.Msg


{-| Route init can't reach Shared; its update can, so send Start to ourselves.
-}
init : ( {}, Effect Msg )
init =
    ( {}, Effect.dispatch Start )


update : Maybe PageUrl -> Msg -> model -> ( model, Effect Msg, Maybe Shared.Msg )
update pageUrl msg model =
    case msg of
        Start ->
            ( model
            , Effect.none
            , pageUrl
                |> Maybe.map Pages.PageUrl.toUrl
                |> Maybe.withDefault blank
                |> Shared.Boot
                |> Just
            )

        FromExplorer m ->
            ( model, Effect.none, Just (Shared.ExplorerMsg m) )


blank : Url
blank =
    { protocol = Url.Https, host = "usaidfiles.net", port_ = Nothing, path = "", query = Nothing, fragment = Nothing }


view : Shared.Model -> List (Html (PagesMsg Msg))
view shared =
    (Explorer.view shared.explorer).body
        |> List.map (Html.map (FromExplorer >> PagesMsg.fromMsg))


{-| For readers and crawlers without JavaScript: the pre-rendered pages.
-}
noscript : List (Html msg) -> Html msg
noscript lead =
    node "noscript"
        []
        (lead
            ++ [ p []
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
        )
