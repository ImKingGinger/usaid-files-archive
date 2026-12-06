module StaticPages exposing (DocRow, chrome, docsIndex)

{-| The two pages that are not explorer pages: the /docs/ index (a plain
crawlable list of every page) and the 404. Same header and status bar as the
old Python pages.
-}

import Html exposing (..)
import Html.Attributes exposing (..)
import PageData
import Ui


chrome : List (Html msg) -> List (Html msg)
chrome content =
    [ header [ class "top" ]
        [ a [ class "brand", href "/" ] [ span [ class "stamp" ] [ text "USAID//FILES" ], span [ class "brand-sub" ] [ text "research terminal" ] ]
        , a [ class "crawl-link", href "/docs/" ] [ text "All documents" ]
        ]
    , main_ [] [ div [ class "page static" ] content ]
    , footer [ class "statusbar" ]
        [ a [ href "/" ] [ text "Explorer" ]
        , a [ href "/docs/" ] [ text "Documents" ]
        , a [ href "/docs/#people" ] [ text "People" ]
        , a [ href "/docs/#organizations" ] [ text "Organizations" ]
        , a [ href "/llms.txt" ] [ text "llms.txt" ]
        , a [ href "https://github.com/ImKingGinger/usaid-files-archive/blob/main/CONTRIBUTING.md", target "_blank", rel "noopener" ] [ text "Contribute" ]
        , span [ class "sb-grow" ] []
        , span [ class "sb-hint" ] [ text "Extracted text. Verify quotes against the official file." ]
        ]
    ]


type alias DocRow =
    { id : String, date : String, type_ : String, title : String, pages : Int }


crumbs : List ( Maybe String, String ) -> Html msg
crumbs parts =
    div [ class "crumbs" ]
        (parts
            |> List.map
                (\( h, label ) ->
                    case h of
                        Just url ->
                            a [ href url ] [ text label ]

                        Nothing ->
                            span [ class "here" ] [ text label ]
                )
            |> List.intersperse (span [ class "sep" ] [ text " / " ])
        )


docTable : List DocRow -> Html msg
docTable docs =
    div [ class "tw" ]
        [ table [ class "t docs" ]
            [ thead [] [ tr [] [ th [] [ text "Date" ], th [] [ text "Type" ], th [] [ text "Title" ], th [ class "n" ] [ text "Pages" ] ] ]
            , tbody []
                (List.map
                    (\d ->
                        tr []
                            [ td [ class "date" ] [ text (Ui.orDash d.date) ]
                            , td [] [ text d.type_ ]
                            , td [ class "ttl" ] [ a [ class "title", href ("/doc/" ++ d.id ++ "/") ] [ text d.title ], div [ class "snippet" ] [ text d.id ] ]
                            , td [ class "n" ] [ text (String.fromInt d.pages) ]
                            ]
                    )
                    docs
                )
            ]
        ]


entryList : String -> List PageData.IndexEntry -> Html msg
entryList kind entries =
    ul [ class "plain dense" ]
        (List.map
            (\e ->
                li [] [ a [ href ("/" ++ kind ++ "/" ++ e.slug ++ "/") ] [ text e.name ], text " ", span [ class "muted" ] [ text e.blurb ] ]
            )
            entries
        )


{-| Every document (newest dated first, undated last), then every person and
organization with a page.
-}
docsIndex : { docCount : Int, pageCount : Int, wordCount : Int, docs : List DocRow, people : List PageData.IndexEntry, orgs : List PageData.IndexEntry } -> List (Html msg)
docsIndex ix =
    [ crumbs [ ( Just "/", "Explorer" ), ( Nothing, "Documents" ) ]
    , div [ class "pagehead" ] [ h1 [] [ text "All documents" ] ]
    , p [ class "summary" ]
        [ text
            ("Static pages for the "
                ++ Ui.thousands ix.docCount
                ++ " internal USAID records in this archive ("
                ++ Ui.thousands ix.pageCount
                ++ " pages, "
                ++ Ui.thousands ix.wordCount
                ++ " words of extracted text). Newest dated records are first; undated records are at the end of the list. Each title links to the full text."
            )
        ]
    , p [ class "pagesub" ]
        [ a [ href "#documents" ] [ text "Documents" ]
        , text " · "
        , a [ href "#people" ] [ text "People" ]
        , text " · "
        , a [ href "#organizations" ] [ text "Organizations" ]
        , text " · "
        , a [ href "/" ] [ text "Interactive explorer" ]
        ]
    , section [ id "documents" ] [ h2 [] [ text ("Documents · " ++ Ui.thousands ix.docCount) ], docTable ix.docs ]
    , section [ id "people" ]
        [ h2 [] [ text ("People · " ++ Ui.thousands (List.length ix.people)) ]
        , p [ class "muted small" ] [ text "Public profiles researched for the explorer, with the documents each person appears in." ]
        , entryList "person" ix.people
        ]
    , section [ id "organizations" ]
        [ h2 [] [ text ("Organizations · " ++ Ui.thousands (List.length ix.orgs)) ]
        , p [ class "muted small" ] [ text "Public profiles researched for the explorer, with the documents that name each organization." ]
        , entryList "org" ix.orgs
        ]
    ]
