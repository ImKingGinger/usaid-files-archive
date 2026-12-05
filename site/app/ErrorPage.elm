module ErrorPage exposing (ErrorPage(..), Model, Msg, head, init, internalError, notFound, statusCode, update, view)

import Effect exposing (Effect)
import Head
import Html exposing (Html)
import Html.Attributes as Attr
import Ports
import StaticPages
import View exposing (View)


type Msg
    = Increment


type alias Model =
    { count : Int
    }


init : ErrorPage -> ( Model, Effect Msg )
init errorPage =
    -- index.ts fills in the path ("" = location.pathname)
    ( { count = 0 }
    , Effect.fromCmd (Ports.pageView { path = "", title = (view errorPage { count = 0 }).title })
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


{-| What 404.html shows for a URL that names a page that does not exist,
e.g. /doc/<unknown>/ (the explorer's own URLs show its "Not found" instead).
-}
view : ErrorPage -> Model -> View Msg
view error model =
    { body =
        [ Html.div []
            (StaticPages.chrome
                [ Html.div [ Attr.class "pagehead" ]
                    [ Html.h1 []
                        [ Html.text <|
                            case error of
                                NotFound ->
                                    "Page not found"

                                InternalError string ->
                                    "Something went wrong: " ++ string
                        ]
                    ]
                , Html.p [ Attr.class "summary" ] [ Html.text "Nothing in the USAID Files archive is published at this address." ]
                , Html.p []
                    [ Html.a [ Attr.class "btn primary", Attr.href "/" ] [ Html.text "Open the explorer" ]
                    , Html.text " "
                    , Html.a [ Attr.class "btn", Attr.href "/docs/" ] [ Html.text "All documents" ]
                    ]
                ]
            )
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
