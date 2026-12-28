module View.SpecDiffView exposing (viewItemChangeCard, viewSpecDiff)

-- Reusable semantic `.spec` diff viewer used in Spec Compare, Rework Review,
-- and the Live Git surface whenever `.spec` files change.
-- Spec: GIT-6, charter.CHG-1, charter.CHG-2, charter.CHG-3, charter.CHG-4, charter.CHG-5

import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Events exposing (onClick)
import Set exposing (Set)
import Types exposing (..)


viewSpecDiff :
    { diff : SpecDiff
    , activeFilter : SpecDiffFilter
    , onFilter : SpecDiffFilter -> Msg
    , expandedUnchanged : Set String
    , onToggleUnchanged : String -> Msg
    , onOpenInSpec : String -> Maybe String -> Msg
    }
    -> Html Msg
viewSpecDiff cfg =
    let
        c =
            cfg.diff.counts

        filteredItems =
            List.filter (matchesDiffFilter cfg.activeFilter) cfg.diff.items
    in
    div [ class "spec-diff-root" ]
        [ div [ class "entry-card", style "margin-bottom" "14px" ]
            [ div [ class "entry-top" ]
                [ div []
                    [ strong [] [ text (cfg.diff.baseLabel ++ " -> " ++ cfg.diff.targetLabel) ]
                    , span [ style "margin-left" "10px", style "color" "var(--fg-muted)" ]
                        [ text (summaryLine c) ]
                    ]
                , div [ style "display" "flex", style "gap" "6px", style "flex-wrap" "wrap" ]
                    [ filterBtn cfg.activeFilter cfg.onFilter DiffFilterAll "All"
                    , filterBtn cfg.activeFilter cfg.onFilter DiffFilterAdded ("Added (" ++ String.fromInt (c.items.added + c.requirements.added) ++ ")")
                    , filterBtn cfg.activeFilter cfg.onFilter DiffFilterChanged ("Changed (" ++ String.fromInt (c.items.changed + c.requirements.changed) ++ ")")
                    , filterBtn cfg.activeFilter cfg.onFilter DiffFilterMoved ("Moved (" ++ String.fromInt (c.items.moved + c.requirements.moved) ++ ")")
                    , filterBtn cfg.activeFilter cfg.onFilter DiffFilterRemoved ("Removed (" ++ String.fromInt (c.items.removed + c.requirements.removed) ++ ")")
                    , if c.weakened > 0 then
                        filterBtn cfg.activeFilter cfg.onFilter DiffFilterWeakened ("Takes away (" ++ String.fromInt c.weakened ++ ")")

                      else
                        text ""
                    ]
                ]
            ]
        , if List.isEmpty cfg.diff.weakenedNotices then
            text ""

          else
            div [ class "entry-card weakened", style "margin-bottom" "16px" ]
                [ div [ class "entry-top" ]
                    [ strong [ style "color" "var(--danger)" ]
                        [ text ("What takes something away from the spec (" ++ String.fromInt (List.length cfg.diff.weakenedNotices) ++ ")") ]
                    ]
                , ul [ style "margin" "6px 0 0", style "padding-left" "18px" ]
                    (List.map
                        (\wn ->
                            li [ style "margin-bottom" "4px" ]
                                [ button
                                    [ class "link-btn mono"
                                    , onClick (cfg.onOpenInSpec wn.itemId wn.entryId)
                                    ]
                                    [ text
                                        (wn.itemTitle
                                            ++ (case wn.entryId of
                                                    Just eid ->
                                                        " #" ++ eid

                                                    Nothing ->
                                                        ""
                                               )
                                        )
                                    ]
                                , text (": " ++ wn.message)
                                ]
                        )
                        cfg.diff.weakenedNotices
                    )
                ]
        , if List.isEmpty filteredItems then
            div [ class "empty-state" ]
                [ h3 [] [ text "No spec changes match" ]
                , p [] [ text "The two specification versions agree on every item in this filter." ]
                ]

          else
            div []
                (List.map
                    (\item ->
                        viewItemChangeCard
                            { item = item
                            , showUnchanged = Set.member item.id cfg.expandedUnchanged
                            , onToggleUnchanged = cfg.onToggleUnchanged
                            , onOpenInSpec = cfg.onOpenInSpec
                            }
                    )
                    filteredItems
                )
        ]


summaryLine : SpecDiffCounts -> String
summaryLine c =
    let
        parts =
            List.filterMap identity
                [ countPiece c.items.added "part added" "parts added"
                , countPiece c.items.changed "part changed" "parts changed"
                , countPiece c.items.moved "part moved" "parts moved"
                , countPiece c.items.removed "part removed" "parts removed"
                , countPiece c.requirements.added "req added" "reqs added"
                , countPiece c.requirements.changed "req changed" "reqs changed"
                , countPiece c.requirements.moved "req moved" "reqs moved"
                , countPiece c.requirements.removed "req removed" "reqs removed"
                ]
    in
    if List.isEmpty parts then
        "No differences"

    else
        String.join " · " parts


countPiece : Int -> String -> String -> Maybe String
countPiece n singular plural =
    if n <= 0 then
        Nothing

    else if n == 1 then
        Just ("1 " ++ singular)

    else
        Just (String.fromInt n ++ " " ++ plural)


filterBtn : SpecDiffFilter -> (SpecDiffFilter -> Msg) -> SpecDiffFilter -> String -> Html Msg
filterBtn current onFilter target labelText =
    button
        [ class
            ("btn btn-sm"
                ++ (if current == target then
                        " btn-active"

                    else
                        ""
                   )
            )
        , onClick (onFilter target)
        ]
        [ text labelText ]


matchesDiffFilter : SpecDiffFilter -> ItemChange -> Bool
matchesDiffFilter filt item =
    case filt of
        DiffFilterAll ->
            True

        DiffFilterAdded ->
            item.kind == "added" || List.any (\r -> r.kind == "added" && r.moved == Nothing) item.requirements

        DiffFilterChanged ->
            item.kind == "changed" && (not (List.isEmpty item.fields) || List.any (\r -> r.kind == "changed") item.requirements)

        DiffFilterMoved ->
            item.kind == "moved" || List.any (\r -> r.moved /= Nothing) item.requirements

        DiffFilterRemoved ->
            item.kind == "removed" || List.any (\r -> r.kind == "removed" && r.moved == Nothing) item.requirements

        DiffFilterWeakened ->
            item.weakened
                /= Nothing
                || List.any (\r -> r.weakened /= Nothing) item.requirements
                || List.any (\s -> rWeak s.weakened) item.stories
                || List.any (\v -> rWeak v.weakened) item.values
                || List.any (\f -> rWeak f.weakened) item.figures


rWeak : Maybe String -> Bool
rWeak w =
    w /= Nothing


viewItemChangeCard :
    { item : ItemChange
    , showUnchanged : Bool
    , onToggleUnchanged : String -> Msg
    , onOpenInSpec : String -> Maybe String -> Msg
    }
    -> Html Msg
viewItemChangeCard cfg =
    let
        it =
            cfg.item
    in
    div
        [ class
            ("entry-card"
                ++ (if it.weakened /= Nothing then
                        " weakened"

                    else
                        ""
                   )
            )
        , style "margin-bottom" "16px"
        ]
        [ div [ class "entry-top" ]
            [ div [ style "display" "flex", style "align-items" "center", style "gap" "8px", style "flex-wrap" "wrap" ]
                [ kindBadge it.kind
                , button [ class "link-btn", style "font-weight" "700", style "font-size" "15px", onClick (cfg.onOpenInSpec it.id Nothing) ]
                    [ text it.title ]
                , span [ class "mono", style "color" "var(--fg-muted)" ]
                    [ text
                        (if String.isEmpty it.id then
                            "(root)"

                         else
                            it.id
                        )
                    ]
                , case it.movedFrom of
                    Just prev ->
                        span [ class "badge badge-done" ] [ text ("moved from " ++ prev) ]

                    Nothing ->
                        text ""
                ]
            , case it.file of
                Just f ->
                    span [ class "mono", style "color" "var(--fg-subtle)" ] [ text f ]

                Nothing ->
                    text ""
            ]
        , case it.weakened of
            Just w ->
                div [ style "color" "var(--danger)", style "font-weight" "600", style "margin-bottom" "8px" ]
                    [ text w ]

            Nothing ->
                text ""
        , div [] (List.map viewFieldChange it.fields)
        , div [] (List.map (viewStoryChange cfg.onOpenInSpec it.id) it.stories)
        , div [] (List.map (viewRequirementChange cfg.onOpenInSpec it.id) it.requirements)
        , div [] (List.map (viewValueChange cfg.onOpenInSpec it.id) it.values)
        , div [] (List.map (viewFigureChange cfg.onOpenInSpec it.id) it.figures)
        , if List.isEmpty it.unchangedRequirements then
            text ""

          else
            div [ style "margin-top" "8px" ]
                [ button [ class "btn btn-sm", onClick (cfg.onToggleUnchanged it.id) ]
                    [ text
                        (if cfg.showUnchanged then
                            "Hide " ++ String.fromInt (List.length it.unchangedRequirements) ++ " unchanged requirements"

                         else
                            "Show " ++ String.fromInt (List.length it.unchangedRequirements) ++ " unchanged requirements for context"
                        )
                    ]
                , if cfg.showUnchanged then
                    div [ style "margin-top" "8px", style "opacity" "0.78" ]
                        (List.map
                            (\r ->
                                div [ style "padding" "6px 8px", style "border-left" "2px solid var(--border)" ]
                                    [ span [ class "mono", style "font-weight" "700", style "margin-right" "8px" ] [ text r.id ]
                                    , text r.text
                                    ]
                            )
                            it.unchangedRequirements
                        )

                  else
                    text ""
                ]
        ]


viewFieldChange : FieldChange -> Html Msg
viewFieldChange fc =
    div [ style "padding" "6px 10px", style "margin-bottom" "6px", style "background" "var(--bg)", style "border-radius" "6px", style "border" "1px solid var(--border-muted)" ]
        [ div [ class "mono", style "font-size" "11px", style "color" "var(--fg-muted)", style "margin-bottom" "3px" ]
            [ text fc.field ]
        , case fc.inline of
            Just parts ->
                div [] (List.map viewInlinePart parts)

            Nothing ->
                div []
                    [ case fc.before of
                        Just b ->
                            div [ class "inline-del", style "display" "block", style "margin-bottom" "3px" ] [ text b ]

                        Nothing ->
                            text ""
                    , case fc.after of
                        Just a ->
                            div [ class "inline-ins", style "display" "block" ] [ text a ]

                        Nothing ->
                            text ""
                    ]
        ]


viewStoryChange : (String -> Maybe String -> Msg) -> String -> StoryChange -> Html Msg
viewStoryChange onOpen itemId sc =
    div [ style "padding" "8px 10px", style "margin-bottom" "6px", style "background" "var(--bg)", style "border-radius" "6px", style "border" "1px solid var(--border-muted)" ]
        [ div [ class "entry-top" ]
            [ div [ style "display" "flex", style "gap" "6px", style "align-items" "center" ]
                [ kindBadge sc.kind
                , button [ class "link-btn entry-id", onClick (onOpen itemId (Just sc.id)) ] [ text sc.id ]
                , span [ class "badge" ] [ text "story" ]
                ]
            , case sc.weakened of
                Just w ->
                    span [ class "badge badge-danger" ] [ text w ]

                Nothing ->
                    text ""
            ]
        , case sc.inlineText of
            Just parts ->
                div [] (List.map viewInlinePart parts)

            Nothing ->
                case ( sc.before, sc.after ) of
                    ( _, Just a ) ->
                        div [] [ text (formatStorySentence a) ]

                    ( Just b, Nothing ) ->
                        div [ class "inline-del" ] [ text (formatStorySentence b) ]

                    _ ->
                        text ""
        ]


viewRequirementChange : (String -> Maybe String -> Msg) -> String -> RequirementChange -> Html Msg
viewRequirementChange onOpen itemId rc =
    div
        [ style "padding" "9px 11px"
        , style "margin-bottom" "6px"
        , style "background" "var(--bg)"
        , style "border-radius" "6px"
        , style "border"
            (if rc.weakened /= Nothing then
                "1px solid var(--danger)"

             else
                "1px solid var(--border-muted)"
            )
        ]
        [ div [ class "entry-top" ]
            [ div [ style "display" "flex", style "gap" "6px", style "align-items" "center", style "flex-wrap" "wrap" ]
                [ case rc.moved of
                    Just mv ->
                        case ( mv.from, mv.to ) of
                            ( Just f, _ ) ->
                                span [ class "badge badge-done" ] [ text ("moved from " ++ f) ]

                            ( _, Just t ) ->
                                span [ class "badge badge-done" ] [ text ("moved to " ++ t) ]

                            _ ->
                                kindBadge rc.kind

                    Nothing ->
                        kindBadge rc.kind
                , button [ class "link-btn entry-id", onClick (onOpen itemId (Just rc.id)) ] [ text rc.id ]
                , levelChangeBadge rc.before rc.after
                , case rc.version of
                    Just (VersionBumped vb) ->
                        span [ class "badge badge-accent" ]
                            [ text ("v" ++ String.fromInt vb.from ++ " -> v" ++ String.fromInt vb.to) ]

                    Just (VersionSame vs) ->
                        span [ class "badge badge-attention" ]
                            [ text ("v" ++ String.fromInt vs.at ++ " unchanged (wording fix?)") ]

                    Nothing ->
                        text ""
                ]
            , case rc.weakened of
                Just w ->
                    span [ class "badge badge-danger" ] [ text w ]

                Nothing ->
                    text ""
            ]
        , case rc.inlineText of
            Just parts ->
                div [] (List.map viewInlinePart parts)

            Nothing ->
                case ( rc.before, rc.after ) of
                    ( Just b, Just a ) ->
                        if b.text == a.text then
                            div [] [ text a.text ]

                        else
                            div []
                                [ div [ class "inline-del", style "margin-bottom" "4px" ] [ text b.text ]
                                , div [ class "inline-ins" ] [ text a.text ]
                                ]

                    ( Nothing, Just a ) ->
                        div [] [ text a.text ]

                    ( Just b, Nothing ) ->
                        div [ class "inline-del" ] [ text b.text ]

                    ( Nothing, Nothing ) ->
                        text ""
        , case rc.version of
            Just (VersionBumped { reason }) ->
                case reason of
                    Just r ->
                        div [ style "margin-top" "6px", style "font-size" "12px", style "color" "var(--fg-muted)" ]
                            [ strong [] [ text "Why: " ], text r ]

                    Nothing ->
                        text ""

            _ ->
                text ""
        ]


viewValueChange : (String -> Maybe String -> Msg) -> String -> ValueChange -> Html Msg
viewValueChange onOpen itemId vc =
    div [ style "padding" "8px 10px", style "margin-bottom" "6px", style "background" "var(--bg)", style "border-radius" "6px", style "border" "1px solid var(--border-muted)" ]
        [ div [ class "entry-top" ]
            [ div [ style "display" "flex", style "gap" "6px", style "align-items" "center" ]
                [ kindBadge vc.kind
                , button [ class "link-btn entry-id", onClick (onOpen itemId (Just vc.id)) ] [ text vc.id ]
                , span [ class "badge" ] [ text "value" ]
                , if vc.unexplained then
                    span [ class "badge badge-attention" ] [ text "value changed without reason in history" ]

                  else
                    text ""
                ]
            , case vc.weakened of
                Just w ->
                    span [ class "badge badge-danger" ] [ text w ]

                Nothing ->
                    text ""
            ]
        , div [ class "mono" ]
            [ case ( vc.before, vc.after ) of
                ( Just b, Just a ) ->
                    span []
                        [ span [ class "inline-del" ] [ text b.displayValue ]
                        , text " -> "
                        , span [ class "inline-ins" ] [ text a.displayValue ]
                        ]

                ( Nothing, Just a ) ->
                    span [ class "inline-ins" ] [ text a.displayValue ]

                ( Just b, Nothing ) ->
                    span [ class "inline-del" ] [ text b.displayValue ]

                ( Nothing, Nothing ) ->
                    text ""
            ]
        , case vc.reason of
            Just r ->
                div [ style "margin-top" "4px", style "font-size" "12px", style "color" "var(--fg-muted)" ]
                    [ strong [] [ text "Why: " ], text r ]

            Nothing ->
                text ""
        ]


viewFigureChange : (String -> Maybe String -> Msg) -> String -> FigureChange -> Html Msg
viewFigureChange onOpen itemId fc =
    div [ style "padding" "8px 10px", style "margin-bottom" "6px", style "background" "var(--bg)", style "border-radius" "6px", style "border" "1px solid var(--border-muted)" ]
        [ div [ class "entry-top" ]
            [ div [ style "display" "flex", style "gap" "6px", style "align-items" "center" ]
                [ kindBadge fc.kind
                , case fc.id of
                    Just fid ->
                        button [ class "link-btn entry-id", onClick (onOpen itemId (Just fid)) ] [ text fid ]

                    Nothing ->
                        span [ class "mono", style "font-size" "12px" ] [ text fc.src ]
                , span [ class "badge" ] [ text "figure" ]
                ]
            , case fc.weakened of
                Just w ->
                    span [ class "badge badge-danger" ] [ text w ]

                Nothing ->
                    text ""
            ]
        , div [ style "font-size" "12.5px", style "color" "var(--fg-muted)" ]
            [ text
                (".spec/"
                    ++ fc.src
                    ++ (fc.after
                            |> Maybe.andThen .caption
                            |> Maybe.map (\c -> " — " ++ c)
                            |> Maybe.withDefault ""
                       )
                )
            ]
        ]


levelChangeBadge : Maybe SpecRequirement -> Maybe SpecRequirement -> Html Msg
levelChangeBadge before after =
    let
        lvl req =
            req |> Maybe.andThen .level |> Maybe.withDefault "must"
    in
    case ( before, after ) of
        ( Just b, Just a ) ->
            if lvl (Just b) /= lvl (Just a) then
                span [ class "badge badge-attention" ] [ text (lvl (Just b) ++ " -> " ++ lvl (Just a)) ]

            else
                span [ class "badge" ] [ text (lvl (Just a)) ]

        ( Nothing, Just a ) ->
            span [ class "badge" ] [ text (lvl (Just a)) ]

        ( Just b, Nothing ) ->
            span [ class "badge" ] [ text (lvl (Just b)) ]

        ( Nothing, Nothing ) ->
            text ""


kindBadge : String -> Html Msg
kindBadge kind =
    let
        cls =
            case kind of
                "added" ->
                    "badge badge-success"

                "removed" ->
                    "badge badge-danger"

                "moved" ->
                    "badge badge-done"

                _ ->
                    "badge badge-attention"
    in
    span [ class cls ] [ text kind ]


viewInlinePart : InlinePart -> Html Msg
viewInlinePart part =
    case part.kind of
        "del" ->
            span [ class "inline-del" ] [ text part.text ]

        "ins" ->
            span [ class "inline-ins" ] [ text part.text ]

        _ ->
            span [] [ text part.text ]
