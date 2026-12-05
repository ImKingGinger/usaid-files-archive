module ErrorPage exposing (ErrorPage(..), Model, Msg, head, init, internalError, notFound, statusCode, update, view)

import Effect exposing (Effect)
import Head
import Html exposing (Html)
import Html.Attributes as Attr
import View exposing (View)


type Msg
    = Increment


type alias Model =
    { count : Int
    }


init : ErrorPage -> ( Model, Effect Msg )
init errorPage =
    ( { count = 0 }
    , Effect.none
    )


update : ErrorPage -> Msg -> Model -> ( Model, Effect Msg )
update errorPage msg model =
    case msg of
        Increment ->
            ( { model | count = model.count + 1 }, Effect.none )


head : ErrorPage -> List Head.Tag
head errorPage =
    []


type ErrorPage
    = NotFound
    | InternalError String


notFound : ErrorPage
notFound =
    NotFound


internalError : String -> ErrorPage
internalError =
    InternalError


view : ErrorPage -> Model -> View Msg
view error model =
    { body =
        [ Html.main_ []
            [ Html.div [ Attr.class "error" ]
                [ Html.h2 []
                    [ Html.text <|
                        case error of
                            NotFound ->
                                "Page not found"

                            InternalError string ->
                                "Something went wrong: " ++ string
                    ]
                , Html.a [ Attr.href "/" ] [ Html.text "Open the explorer" ]
                , Html.text " · "
                , Html.a [ Attr.href "/docs/" ] [ Html.text "All documents" ]
                ]
            ]
        ]
    , title =
        case error of
            NotFound ->
                "Page not found · The USAID Files"

            InternalError string ->
                "Unexpected Error"
    }


statusCode : ErrorPage -> number
statusCode error =
    case error of
        NotFound ->
            404

        InternalError _ ->
            500
