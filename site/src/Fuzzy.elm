module Fuzzy exposing (score)

{-| Fuzzy match score (higher is better), or Nothing if some query token
doesn't match. Substring and word-start hits beat scattered subsequences.
-}


score : String -> String -> Maybe Int
score query target =
    let
        tl =
            String.toLower target

        tokens =
            String.words (String.toLower query)
    in
    if List.isEmpty tokens then
        Just 0

    else
        List.foldl
            (\tok acc ->
                case acc of
                    Nothing ->
                        Nothing

                    Just s ->
                        tokenScore tok tl |> Maybe.map ((+) s)
            )
            (Just 0)
            tokens
            |> Maybe.map (\s -> s - String.length target // 4)


tokenScore : String -> String -> Maybe Int
tokenScore tok target =
    case String.indexes tok target of
        idx :: _ ->
            let
                wordStart =
                    idx == 0 || List.member (String.slice (idx - 1) idx target) [ " ", "-", "/", "(", ".", "_", ":" ]

                exact =
                    tok == target
            in
            Just
                (100
                    + 10
                    * String.length tok
                    + (if wordStart then
                        60

                       else
                        0
                      )
                    + (if idx == 0 then
                        40

                       else
                        0
                      )
                    + (if exact then
                        200

                       else
                        0
                      )
                )

        [] ->
            if String.length tok < 3 then
                Nothing

            else
                subseq (String.toList tok) (String.toList target) True 0 0


{-| Scattered match: every query char in order. Rewards runs and word starts.
-}
subseq : List Char -> List Char -> Bool -> Int -> Int -> Maybe Int
subseq q t prevBoundary run acc =
    case q of
        [] ->
            Just acc

        qc :: qrest ->
            case t of
                [] ->
                    Nothing

                tc :: trest ->
                    let
                        boundary =
                            tc == ' ' || tc == '-' || tc == '/' || tc == '(' || tc == '.'
                    in
                    if tc == qc then
                        subseq qrest
                            trest
                            boundary
                            (run + 1)
                            (acc
                                + 3
                                + run
                                * 4
                                + (if prevBoundary then
                                    12

                                   else
                                    0
                                  )
                            )

                    else
                        subseq q trest boundary 0 acc
