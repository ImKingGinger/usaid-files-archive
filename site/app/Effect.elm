module Effect exposing (Effect(..), batch, dispatch, fromCmd, fromNav, map, none, perform, testPerform)

{-|

@docs Effect, batch, dispatch, fromCmd, fromNav, map, none, perform, testPerform

-}

import Browser.Navigation
import Form
import Http
import Pages.Fetcher
import Task
import Test.PagesProgram.SimulatedEffect as SimulatedEffect exposing (SimulatedEffect)
import Types
import Url exposing (Url)


{-| -}
type Effect msg
    = None
    | Cmd (Cmd msg)
    | Batch (List (Effect msg))
    | PushUrl String
    | ReplaceUrl String
    | Back
    | Load String
    | SetField { formId : String, name : String, value : String }
    | FetchRouteData
        { data : Maybe FormData
        , toMsg : Result Http.Error Url -> msg
        }
    | Submit
        { values : FormData
        , toMsg : Result Http.Error Url -> msg
        }
    | SubmitFetcher (Pages.Fetcher.Fetcher msg)


{-| -}
none : Effect msg
none =
    None


{-| -}
batch : List (Effect msg) -> Effect msg
batch =
    Batch


{-| -}
fromCmd : Cmd msg -> Effect msg
fromCmd =
    Cmd


{-| Send a message to yourself right away (route init can't reach Shared,
update can).
-}
dispatch : msg -> Effect msg
dispatch msg =
    Cmd (Task.perform identity (Task.succeed msg))


{-| The explorer's navigation requests (it has no key of its own).
-}
fromNav : List Types.NavReq -> Effect msg
fromNav reqs =
    Batch
        (List.map
            (\r ->
                case r of
                    Types.Push href ->
                        PushUrl href

                    Types.Replace href ->
                        ReplaceUrl href

                    Types.Back ->
                        Back

                    Types.Load href ->
                        Load href
            )
            reqs
        )


{-| -}
map : (a -> b) -> Effect a -> Effect b
map fn effect =
    case effect of
        None ->
            None

        Cmd cmd ->
            Cmd (Cmd.map fn cmd)

        Batch list ->
            Batch (List.map (map fn) list)

        PushUrl href ->
            PushUrl href

        ReplaceUrl href ->
            ReplaceUrl href

        Back ->
            Back

        Load href ->
            Load href

        FetchRouteData fetchInfo ->
            FetchRouteData
                { data = fetchInfo.data
                , toMsg = fetchInfo.toMsg >> fn
                }

        Submit fetchInfo ->
            Submit
                { values = fetchInfo.values
                , toMsg = fetchInfo.toMsg >> fn
                }

        SetField info ->
            SetField info

        SubmitFetcher fetcher ->
            fetcher
                |> Pages.Fetcher.map fn
                |> SubmitFetcher


{-| -}
perform :
    { fetchRouteData :
        { data : Maybe FormData
        , toMsg : Result Http.Error Url -> pageMsg
        }
        -> Cmd msg
    , submit :
        { values : FormData
        , toMsg : Result Http.Error Url -> pageMsg
        }
        -> Cmd msg
    , runFetcher :
        Pages.Fetcher.Fetcher pageMsg
        -> Cmd msg
    , fromPageMsg : pageMsg -> msg
    , key : Browser.Navigation.Key
    , setField : { formId : String, name : String, value : String } -> Cmd msg
    }
    -> Effect pageMsg
    -> Cmd msg
perform ({ fromPageMsg, key } as helpers) effect =
    case effect of
        None ->
            Cmd.none

        Cmd cmd ->
            Cmd.map fromPageMsg cmd

        SetField info ->
            helpers.setField info

        Batch list ->
            Cmd.batch (List.map (perform helpers) list)

        PushUrl href ->
            Browser.Navigation.pushUrl key href

        ReplaceUrl href ->
            Browser.Navigation.replaceUrl key href

        Back ->
            Browser.Navigation.back key 1

        Load href ->
            Browser.Navigation.load href

        FetchRouteData fetchInfo ->
            helpers.fetchRouteData
                fetchInfo

        Submit record ->
            helpers.submit record

        SubmitFetcher record ->
            helpers.runFetcher record


{-| Decompose an Effect into a SimulatedEffect for the test framework.
-}
testPerform : Effect msg -> SimulatedEffect msg
testPerform effect =
    case effect of
        None ->
            SimulatedEffect.none

        Cmd _ ->
            SimulatedEffect.none

        Batch list ->
            SimulatedEffect.batch (List.map testPerform list)

        PushUrl _ ->
            SimulatedEffect.none

        ReplaceUrl _ ->
            SimulatedEffect.none

        Back ->
            SimulatedEffect.none

        Load _ ->
            SimulatedEffect.none

        SetField info ->
            SimulatedEffect.setField info

        FetchRouteData _ ->
            SimulatedEffect.none

        Submit _ ->
            SimulatedEffect.none

        SubmitFetcher fetcher ->
            SimulatedEffect.submitFetcher fetcher


type alias FormData =
    { fields : List ( String, String )
    , method : Form.Method
    , action : String
    , id : Maybe String
    }
