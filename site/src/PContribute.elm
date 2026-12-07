module PContribute exposing (view)

{-| /contribute/: how anyone can add to the site. Contributions are posts on X
tagged #usaidfilesnet; a bot checks each against the documents, replies, and
files it for the maintainers (docs/x-intake.md). Needs no data to render, so
the pre-rendered page carries all of it.
-}

import Html exposing (..)
import Html.Attributes exposing (..)
import Types exposing (..)
import Ui


view : Model -> Html Msg
view model =
    let
        community =
            Ui.findingsList model |> List.filter (\f -> f.kind == "community") |> List.reverse

        kinds =
            [ ( "Research", "A path through the documents, a pattern, a connection.", "GDI went from a 2021 presentation to a 2022 concept note: publication-064 → -063 → -071 → -065" )
            , ( "Data", "Something wrong on a page, or a public source we don't have yet.", "This person is at Google, not Meta: see publication-120. Or: Org X got a $2M State award in 2022, usaspending.gov/…" )
            , ( "Method", "A better way to connect or index the data.", "YouTube staff use google.com addresses, so match them to YouTube, not Google." )
            , ( "Site", "Something the explorer should do.", "Let me export a person's timeline as CSV." )
            ]

        step n title_ body =
            li [] [ span [ class "cstep-n" ] [ text n ], div [] [ strong [] [ text title_ ], text (" " ++ body) ] ]
    in
    div [ class "page contribute" ]
        [ div [ class "crumbs" ] [ span [ class "here" ] [ text "Contribute" ] ]
        , div [ class "pagehead" ] [ h1 [] [ text "Contribute: post it on X with #usaidfilesnet" ] ]
        , p [ class "contrib-lede" ]
            [ text "Know something about these documents? Post it on X with "
            , strong [] [ text "#usaidfilesnet" ]
            , text ". Every tagged post is checked against the 459 released documents and answered under your post. What holds up is added to this site, credited to you, with a link to your post."
            ]
        , p [ class "contrib-cta" ]
            [ a [ class "btn primary", href (Ui.xPostUrl "USAID Files" "/"), target "_blank", rel "noopener" ] [ text "Post on X with #usaidfilesnet" ]
            , span [ class "muted small" ] [ text "Or use the “Post it on X” link on any page: it adds that page's link, so we know exactly what you mean." ]
            ]
        , div [ class "grid" ]
            [ div [ class "s6 stack" ]
                [ Ui.panel "" "WHAT" "What's useful" []
                    [ ul [ class "plain contrib-kinds" ]
                        (List.map
                            (\( k, what, eg ) ->
                                li []
                                    [ strong [] [ text k ]
                                    , text (" " ++ what)
                                    , div [ class "contrib-eg" ] [ text ("“" ++ eg ++ " #usaidfilesnet”") ]
                                    ]
                            )
                            kinds
                        )
                    ]
                , Ui.panel "" "TIPS" "Make it count" []
                    [ ul [ class "plain dense" ]
                        [ li [] [ text "Link the page: usaidfiles.net links show a preview card on X and tell us what you mean." ]
                        , li [] [ text "Cite document ids (publication-063, batch-2-020) and quote them. Quotes are checked word for word." ]
                        , li [] [ text "Threads are fine: we read the whole thread." ]
                        ]
                    ]
                ]
            , div [ class "s6 stack" ]
                [ Ui.panel "" "NEXT" "What happens to your post" []
                    [ ol [ class "plain contrib-steps" ]
                        [ step "1" "Checked." "Our bot reads it, checks it against the documents and any sources you link, and gives a verdict: verified, needs a source, or not supported."
                        , step "2" "Answered." "It replies under your post with what the documents say and a link to the right page."
                        , step "3" "Queued." "The post and the review are filed publicly on GitHub for the maintainers."
                        , step "4" "Added and credited." "Verified research becomes a community finding with your @handle and a link to your post, on every page it cites. The bot replies again when it's live."
                        ]
                    ]
                , Ui.panel "" "RULES" "Ground rules" []
                    [ ul [ class "plain dense" ]
                        [ li [] [ text "Public sources only, and cite them." ]
                        , li [] [ text "Public professional information only: no home addresses, phone numbers, personal emails, family, health or personal donations, about anyone. Posts with them get no reply." ]
                        , li [] [ text "Two names on one email header means they were on the same message, not that they had a relationship." ]
                        , li [] [ text "Claims are judged on the documents, whoever makes them." ]
                        ]
                    ]
                , Ui.panel "" "CRED" ("Community findings · " ++ String.fromInt (List.length community)) [ a [ href "/findings/?kind=community" ] [ text "all →" ] ]
                    (if List.isEmpty community then
                        [ p [ class "muted" ] [ text "None yet. Yours could be the first." ] ]

                     else
                        List.map (Ui.findingRow model) (List.take 8 community)
                    )
                ]
            ]
        , p [ class "muted small contrib-dev" ]
            [ text "Developers: "
            , a [ href "https://github.com/ImKingGinger/usaid-files-archive/blob/main/CONTRIBUTING.md", target "_blank", rel "noopener" ] [ text "CONTRIBUTING.md" ]
            , text " and pull requests. Agents: "
            , a [ href "/llms.txt" ] [ text "llms.txt" ]
            , text " (WebMCP has draft_contribution and verify_quote)."
            ]
        ]
