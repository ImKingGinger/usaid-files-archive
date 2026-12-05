module Api exposing (routes)

{-| Files that are not elm-pages pages.

  - 404.html: GitHub Pages serves it for any missing path. It is plain HTML
    (rendered from Elm here, no app bundle: there is no route to hydrate), so
    gtag's own page_view counts the visit.

sitemap.xml, robots.txt and llms.txt are files in public/ (the sitemap is
written by scripts/page_index.py from the same page list the routes use).

-}

import ApiRoute exposing (ApiRoute)
import BackendTask exposing (BackendTask)
import FatalError exposing (FatalError)
import Html exposing (..)
import Html.Attributes exposing (..)
import PageData
import Route exposing (Route)
import StaticPages


routes :
    BackendTask FatalError (List Route)
    -> (Maybe { indent : Int, newLines : Bool } -> Html Never -> String)
    -> List (ApiRoute ApiRoute.Response)
routes _ htmlToString =
    [ ApiRoute.succeed
        (PageData.pages
            |> BackendTask.map (\p -> notFoundPage p.notFound (htmlToString Nothing))
        )
        |> ApiRoute.literal "404.html"
        |> ApiRoute.single
    ]


notFoundPage : PageData.NotFoundMeta -> (Html Never -> String) -> String
notFoundPage meta render =
    String.join "\n"
        [ "<!DOCTYPE html>"
        , "<html lang=\"en\">"
        , "<head>"
        , "<meta charset=\"utf-8\">"
        , "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1, viewport-fit=cover\">"
        , "<title>" ++ escape meta.title ++ "</title>"
        , "<meta name=\"description\" content=\"" ++ escape meta.description ++ "\">"
        , "<meta name=\"robots\" content=\"noindex\">"
        , "<meta name=\"theme-color\" content=\"#07090b\">"
        , "<meta property=\"og:image\" content=\"https://usaidfiles.net/og-image.png\">"
        , "<script async src=\"https://www.googletagmanager.com/gtag/js?id=G-31612W4W8F\"></script>"
        , "<script>"
        , "  window.dataLayer = window.dataLayer || [];"
        , "  function gtag(){dataLayer.push(arguments);}"
        , "  gtag('js', new Date());"
        , "  gtag('config', 'G-31612W4W8F');"
        , "</script>"
        , "<link rel=\"icon\" href=\"data:,\">"
        , "<link rel=\"stylesheet\" href=\"/style.css\">"
        , "</head>"
        , "<body>"
        , render (body meta)
        , "</body>"
        , "</html>"
        , ""
        ]


body : PageData.NotFoundMeta -> Html Never
body meta =
    div []
        (StaticPages.chrome
            [ div [ class "pagehead" ] [ h1 [] [ text "Page not found" ] ]
            , p [ class "summary" ] [ text meta.description ]
            , p []
                [ a [ class "btn primary", href "/" ] [ text "Open the explorer" ]
                , text " "
                , a [ class "btn", href "/docs/" ] [ text "All documents" ]
                ]
            ]
        )


escape : String -> String
escape =
    String.replace "&" "&amp;" >> String.replace "<" "&lt;" >> String.replace ">" "&gt;" >> String.replace "\"" "&quot;"
