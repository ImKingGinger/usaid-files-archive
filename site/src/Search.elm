module Search exposing
    ( Query
    , count
    , firstHit
    , highlight
    , isEmpty
    , matches
    , matchesText
    , parse
    , snippet
    )

{-| Document search, the same syntax as public/webmcp.js: words are ANDed,
"quoted phrases" match as a unit, OR (or |) separates alternatives, and a
leading - excludes. Unlike a plain substring test, every term must start and
end on a word boundary, so IRC does not match "circle" (a phrase may still
contain spaces). Highlighting uses the same matcher, so what is marked is
exactly what matched.
-}

import Html exposing (Html, mark, text)


type alias Group =
    { must : List String, not : List String }


type alias Query =
    List Group


isEmpty : Query -> Bool
isEmpty =
    List.isEmpty


{-| Tokens: "quoted phrase", -"quoted", -word, word, OR, |.
-}
tokens : String -> List ( Bool, Bool, String )
tokens raw =
    let
        go chars acc =
            case chars of
                [] ->
                    List.reverse acc

                c :: rest ->
                    if c == ' ' || c == '\t' || c == '\n' then
                        go rest acc

                    else
                        let
                            ( neg, afterNeg ) =
                                if c == '-' then
                                    ( True, rest )

                                else
                                    ( False, chars )
                        in
                        case afterNeg of
                            '"' :: inner ->
                                let
                                    phrase =
                                        takeUntil '"' inner

                                    remaining =
                                        List.drop (List.length phrase + 1) inner
                                in
                                if List.isEmpty phrase then
                                    go remaining acc

                                else
                                    go remaining (( neg, True, String.fromList phrase ) :: acc)

                            _ ->
                                let
                                    word =
                                        takeUntilSpace chars
                                in
                                go (List.drop (List.length word) chars) (( False, False, String.fromList word ) :: acc)
    in
    go (String.toList raw) []


takeUntil : Char -> List Char -> List Char
takeUntil stop cs =
    case cs of
        c :: rest ->
            if c == stop then
                []

            else
                c :: takeUntil stop rest

        [] ->
            []


takeUntilSpace : List Char -> List Char
takeUntilSpace cs =
    case cs of
        c :: rest ->
            if c == ' ' || c == '\t' || c == '\n' then
                []

            else
                c :: takeUntilSpace rest

        [] ->
            []


parse : String -> Query
parse raw =
    let
        step ( neg, quoted, tok ) ( groups, cur ) =
            if not quoted && (tok == "OR" || tok == "|") then
                if List.isEmpty cur.must && List.isEmpty cur.not then
                    ( groups, cur )

                else
                    ( cur :: groups, Group [] [] )

            else
                let
                    isNeg =
                        neg || (not quoted && String.startsWith "-" tok && String.length tok > 1)

                    term =
                        (if not quoted && String.startsWith "-" tok then
                            String.dropLeft 1 tok

                         else
                            tok
                        )
                            |> String.toLower
                            |> String.words
                            |> String.join " "
                in
                if term == "" then
                    ( groups, cur )

                else if isNeg then
                    ( groups, { cur | not = cur.not ++ [ term ] } )

                else
                    ( groups, { cur | must = cur.must ++ [ term ] } )

        ( gs, last ) =
            List.foldl step ( [], Group [] [] ) (tokens raw)
    in
    List.reverse
        (if List.isEmpty last.must && List.isEmpty last.not then
            gs

         else
            last :: gs
        )


isWordChar : Char -> Bool
isWordChar c =
    Char.isAlphaNum c || Char.toCode c > 127


charAt : Int -> String -> Maybe Char
charAt i s =
    if i < 0 then
        Nothing

    else
        String.slice i (i + 1) s |> String.uncons |> Maybe.map Tuple.first


{-| Start offsets of `term` in `hay` (both lower case) that sit on word
boundaries. A term whose own edge is not a letter or digit ("u.s.") needs
no boundary on that side.
-}
hits : String -> String -> List Int
hits term hay =
    let
        n =
            String.length term

        edgeL =
            String.uncons term |> Maybe.map (Tuple.first >> isWordChar) |> Maybe.withDefault False

        edgeR =
            String.right 1 term |> String.uncons |> Maybe.map (Tuple.first >> isWordChar) |> Maybe.withDefault False

        okAt i =
            (not edgeL || not (charAt (i - 1) hay |> Maybe.map isWordChar |> Maybe.withDefault False))
                && (not edgeR || not (charAt (i + n) hay |> Maybe.map isWordChar |> Maybe.withDefault False))
    in
    if n == 0 then
        []

    else
        String.indexes term hay |> List.filter okAt


has : String -> String -> Bool
has term hay =
    String.contains term hay && not (List.isEmpty (hits term hay))


{-| Does a document match? `title` and `text` are lower case; a term may be
in either.
-}
matches : Query -> String -> String -> Bool
matches q title txt =
    let
        found t =
            has t title || has t txt
    in
    List.any (\g -> List.all found g.must && not (List.any found g.not)) q


matchesText : Query -> String -> Bool
matchesText q hay =
    matches q "" hay


{-| The first positive term that occurs in `hay`, and where.
-}
firstHit : Query -> String -> Maybe ( Int, String )
firstHit q hay =
    q
        |> List.concatMap .must
        |> List.filterMap (\t -> hits t hay |> List.head |> Maybe.map (\i -> ( i, t )))
        |> List.sortBy Tuple.first
        |> List.head


{-| "…context around the first hit…", or Nothing.
-}
snippet : Query -> String -> String -> Maybe String
snippet q lower orig =
    firstHit q lower
        |> Maybe.map
            (\( idx, t ) ->
                "…" ++ (String.slice (Basics.max 0 (idx - 70)) (idx + String.length t + 90) orig |> String.words |> String.join " ") ++ "…"
            )


{-| Non-overlapping (start, end) ranges of every positive term.
-}
ranges : Query -> String -> List ( Int, Int )
ranges q lower =
    q
        |> List.concatMap .must
        |> List.concatMap (\t -> hits t lower |> List.map (\i -> ( i, i + String.length t )))
        |> List.sort
        |> List.foldl
            (\( a, b ) acc ->
                case acc of
                    ( pa, pb ) :: rest ->
                        if a < pb then
                            ( pa, Basics.max pb b ) :: rest

                        else
                            ( a, b ) :: acc

                    [] ->
                        [ ( a, b ) ]
            )
            []
        |> List.reverse


count : Query -> String -> Int
count q s =
    List.length (ranges q (String.toLower s))


{-| `s` with every match marked.
-}
highlight : Query -> String -> List (Html msg)
highlight q s =
    let
        go pos rs acc =
            case rs of
                [] ->
                    List.reverse (text (String.dropLeft pos s) :: acc)

                ( a, b ) :: rest ->
                    go b rest (mark [] [ text (String.slice a b s) ] :: text (String.slice pos a s) :: acc)
    in
    if List.isEmpty q then
        [ text s ]

    else
        go 0 (ranges q (String.toLower s)) []
