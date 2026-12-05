module Route.Person.Slug_ exposing (ActionData, Data, Model, Msg, route)

{-| /person/<slug>/: someone with a researched profile (people.json), shown
with the explorer's person page (PPerson.viewPerson) for the extracted person
the profile was matched to. Slugs and matching: scripts/page_index.py.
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
    { slug : String }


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
    PageData.pages |> BackendTask.map (.people >> List.map (\p -> { slug = p.slug }))


data : RouteParams -> BackendTask FatalError Data
data { slug } =
    PageData.pages
        |> BackendTask.andThen
            (\allPages ->
                case List.filter (\p -> p.slug == slug) allPages.people of
                    [ { meta, pid } ] ->
                        case pid of
                            Just id ->
                                BackendTask.map2
                                    (\explorer ctx ->
                                        Snapshot.forPerson explorer id
                                            |> Maybe.map (\snap -> { title = meta.title, path = meta.path, route = Types.PersonR id, meta = meta, snapshot = { snap | contexts = ctx } })
                                    )
                                    PageData.explorer
                                    (PageData.contexts ("p:" ++ id))
                                    |> BackendTask.andThen (orFail ("No extracted person " ++ id))

                            Nothing ->
                                BackendTask.fail (FatalError.fromString ("The profile for " ++ slug ++ " matches no extracted person (see scripts/page_index.py match_people)"))

                    _ ->
                        BackendTask.fail (FatalError.fromString ("No person page " ++ slug))
            )


orFail : String -> Maybe a -> BackendTask FatalError a
orFail why m =
    case m of
        Just a ->
            BackendTask.succeed a

        Nothing ->
            BackendTask.fail (FatalError.fromString why)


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
