module View.SpecView exposing
    ( findSpecEntries
    , suggestRequirementId
    , suggestStoryId
    , viewSpecSurface
    )

-- Charter `.spec` browser, search/index, mood boards, visual storyboards,
-- part-scoped `dependsOn` flow graphs, semantic branch/working comparison,
-- rework forms, direct `.spec/` disk apply, and standalone agent prompts.
-- Spec: APP-5, charter.SPC-1, charter.SPC-2, charter.SPC-3, charter.SPC-4, charter.SPC-6, charter.SPC-7, charter.SPC-8, charter.SPC-9, charter.SPC-10, charter.SPC-11, charter.SPC-12, charter.SPC-13, charter.SPC-14, charter.SPC-15, charter.SPC-16, charter.SPC-17, charter.SPC-18, charter.SPC-24, charter.SPC-25, charter.SPC-27, charter.SPC-28, charter.SPC-29, charter.CHG-1, charter.CHG-3, charter.CHG-6, charter.RWK-1, charter.RWK-2, charter.RWK-3, charter.RWK-4, charter.RWK-5, charter.RWK-6, SRW-5, AGT-5

import Dict exposing (Dict)
import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Events exposing (onCheck, onClick, onInput, onSubmit)
import Json.Decode as Decode
import Set exposing (Set)
import Types exposing (..)
import View.SpecDiffView as SpecDiffView


type alias SearchEntry =
    { kind : String
    , id : String
    , nodeId : String
    , nodeTitle : String
    , text : String
    , more : String
    , deprecated : Bool
    }


viewSpecSurface : Model -> Html Msg
viewSpecSurface model =
    let
        branches =
            model.gitOverview |> Maybe.map .branches |> Maybe.withDefault []
    in
    div [ style "display" "flex", style "flex-direction" "column", style "width" "100%", style "height" "100%" ]
        [ viewSpecTopBar model branches
        , case model.loadedSpec of
            Nothing ->
                div [ class "empty-state" ] [ h3 [] [ text "Loading specification…" ] ]

            Just spec ->
                case model.specSubView of
                    SpecCompareView ->
                        viewSpecComparePane model spec branches

                    SpecBrowseView ->
                        if not spec.hasSpec then
                            viewNoSpecEmptyState model spec

                        else
                            div [ class "split-pane", style "flex" "1" ]
                                (if model.specOutlineOpen then
                                    [ viewSpecOutlineSidebar model spec
                                    , node "atlas-pane-resizer" [ attribute "axis" "x" ] []
                                    , viewSpecMainReader model spec
                                    ]

                                 else
                                    [ viewSpecMainReader model spec ]
                                )
        , viewReworkReviewModal model
        , viewSpecLightboxModal model
        ]


viewSpecTopBar : Model -> List String -> Html Msg
viewSpecTopBar model branches =
    let
        reworkCount =
            model.loadedSpec |> Maybe.map (\s -> List.length s.reworkedIds) |> Maybe.withDefault 0

        reworkOn =
            model.loadedSpec |> Maybe.map .reworkActive |> Maybe.withDefault False
    in
    div [ class "git-summary-strip" ]
        [ div [ style "display" "flex", style "align-items" "center", style "gap" "8px", style "flex-wrap" "wrap" ]
            [ button
                [ class
                    ("btn btn-sm"
                        ++ (if model.specSubView == SpecBrowseView then
                                " btn-active"

                            else
                                ""
                           )
                    )
                , onClick (SetSpecSubView SpecBrowseView)
                ]
                [ text "Browse Spec" ]
            , button
                [ class
                    ("btn btn-sm"
                        ++ (if model.specSubView == SpecCompareView then
                                " btn-active"

                            else
                                ""
                           )
                    )
                , onClick (SetSpecSubView SpecCompareView)
                ]
                [ text "Compare Specs" ]
            , if model.specSubView == SpecBrowseView && (model.loadedSpec |> Maybe.map .hasSpec |> Maybe.withDefault False) then
                button
                    [ class
                        ("btn btn-sm"
                            ++ (if not model.specOutlineOpen then
                                    " btn-active"

                                else
                                    ""
                               )
                        )
                    , onClick ToggleSpecOutline
                    , title "Toggle the left specification outline sidebar for full-window reading"
                    ]
                    [ text
                        (if model.specOutlineOpen then
                            "Hide outline"

                         else
                            "Show outline"
                        )
                    ]

              else
                text ""
            , if model.specSubView == SpecBrowseView then
                select
                    [ class "select"
                    , value model.specSource
                    , onInput SetSpecSource
                    ]
                    (option [ value "working" ] [ text "Source: Working tree (.spec)" ]
                        :: option [ value "HEAD" ] [ text "Source: Git HEAD" ]
                        :: List.map (\b -> option [ value b ] [ text ("Branch: " ++ b) ]) branches
                    )

              else
                text ""
            ]
        , div [ style "display" "flex", style "align-items" "center", style "gap" "6px", style "flex-wrap" "wrap" ]
            [ if (model.loadedSpec |> Maybe.map .hasSpec |> Maybe.withDefault False) && model.specSubView == SpecBrowseView then
                button
                    [ class "btn btn-sm"
                    , onClick (RequestSpecAgentTask "write")
                    , title "Send standalone .spec improvement & repair briefing (from madsbuch/specs) to an in-app CLI agent session"
                    ]
                    [ text "Improve .spec with Agent" ]

              else
                text ""
            , if (model.loadedSpec |> Maybe.map .hasSpec |> Maybe.withDefault False) && model.specSubView == SpecBrowseView then
                button
                    [ class "btn btn-sm"
                    , onClick (RequestSpecAgentTask "consistency")
                    , title "Send standalone .spec consistency-check briefing to an in-app CLI agent session"
                    ]
                    [ text "Check consistency" ]

              else
                text ""
            , if model.specSource == "working" && model.specSubView == SpecBrowseView then
                button
                    [ class
                        ("btn btn-sm"
                            ++ (if reworkOn then
                                    " btn-active"

                                else
                                    ""
                               )
                        )
                    , onClick (ToggleReworkMode (not reworkOn))
                    ]
                    [ text
                        (if reworkOn then
                            "✎ Reworking"
                                ++ (if reworkCount > 0 then
                                        " (" ++ String.fromInt reworkCount ++ ")"

                                    else
                                        ""
                                   )

                         else
                            "✎ Rework spec"
                        )
                    ]

              else
                text ""
            , if reworkOn && reworkCount > 0 then
                button [ class "btn btn-sm btn-primary", onClick OpenReworkReviewModal ]
                    [ text ("Review & Hand Over / Apply (" ++ String.fromInt reworkCount ++ ")") ]

              else
                text ""
            , if reworkOn && reworkCount > 0 then
                button [ class "btn btn-sm btn-danger", onClick DiscardAllRework ]
                    [ text "Discard draft" ]

              else
                text ""
            ]
        ]


viewNoSpecEmptyState : Model -> LoadedSpec -> Html Msg
viewNoSpecEmptyState model spec =
    div [ class "empty-state" ]
        [ h3 [] [ text "No .spec folder on this source" ]
        , p []
            [ text "A "
            , span [ class "mono" ] [ text ".spec" ]
            , text " folder at the root of a repository says what the work is meant to be and do: one JSON file per part, with stories, versioned requirements, dependency flows, named values and reference or storyboard media."
            ]
        , div [ style "display" "flex", style "gap" "8px", style "justify-content" "center", style "flex-wrap" "wrap" ]
            [ button
                [ class "btn btn-primary"
                , onClick (RequestSpecAgentTask "write")
                ]
                [ text "Initialize .spec with Agent" ]
            , if model.specSource == "working" then
                button
                    [ class "btn"
                    , onClick
                        (OpenEditPartForm ""
                            { schema = Nothing
                            , title = model.workspace |> Maybe.map .name |> Maybe.withDefault "Project"
                            , summary = Just ""
                            , deprecation = Nothing
                            , order = Nothing
                            , layout = Nothing
                            , description = Just ""
                            , stories = []
                            , requirements = []
                            , values = []
                            , figures = []
                            , dependsOn = []
                            , related = []
                            , imports = []
                            , shared = Nothing
                            , groundwork = []
                            }
                        )
                    ]
                    [ text "+ Start .spec/index.json in Atlas" ]

              else
                text ""
            ]
        , if spec.reworkActive then
            viewActiveReworkForm model spec ""

          else
            text ""
        ]


viewSpecOutlineSidebar : Model -> LoadedSpec -> Html Msg
viewSpecOutlineSidebar model spec =
    let
        rootTitle =
            Dict.get "" spec.nodes |> Maybe.map .title |> Maybe.withDefault "Overview"
    in
    aside [ class "side-column" ]
        [ div [ class "side-header" ]
            [ div [ class "side-title-row" ]
                [ span [ class "side-title" ]
                    [ text ("Outline · " ++ String.fromInt spec.counts.requirements ++ " reqs") ]
                , if spec.reworkActive then
                    button [ class "btn btn-sm", onClick (OpenAddPartForm model.selectedSpecNode) ]
                        [ text "+ Part" ]

                  else
                    text ""
                ]
            ]
        , div [ class "side-scroll" ]
            ([ button
                [ class
                    ("tree-row"
                        ++ (if model.selectedSpecNode == "" then
                                " selected"

                            else
                                ""
                           )
                    )
                , onClick (SelectSpecNode "" Nothing)
                ]
                [ span [ class "tree-name", style "font-weight" "700" ] [ text (rootTitle ++ " (Index)") ]
                , if List.member "" spec.reworkedIds then
                    span [ class "badge badge-attention" ] [ text "draft" ]

                  else
                    text ""
                ]
             ]
                ++ (if List.isEmpty spec.rootChildrenShared then
                        []

                    else
                        div [ class "side-title", style "padding" "10px 8px 4px" ] [ text "Shared parts" ]
                            :: List.concatMap (viewOutlineNode 0 model.selectedSpecNode spec) spec.rootChildrenShared
                            ++ [ div [ class "side-title", style "padding" "10px 8px 4px" ] [ text "Own parts" ] ]
                   )
                ++ List.concatMap (viewOutlineNode 0 model.selectedSpecNode spec) spec.rootChildrenOwn
            )
        ]


viewOutlineNode : Int -> String -> LoadedSpec -> String -> List (Html Msg)
viewOutlineNode depth selectedId spec nodeId =
    case Dict.get nodeId spec.nodes of
        Nothing ->
            []

        Just n ->
            let
                pad =
                    String.fromInt (10 + depth * 14) ++ "px"

                reqCount =
                    n.item
                        |> Maybe.map (\it -> List.length (List.filter (\r -> r.deprecation == Nothing) it.requirements))
                        |> Maybe.withDefault 0

                isDeprecated =
                    n.item |> Maybe.andThen .deprecation |> (/=) Nothing

                sharedBadge =
                    n.item
                        |> Maybe.andThen .shared
                        |> Maybe.map
                            (\sh ->
                                span [ style "display" "inline-flex", style "align-items" "center", style "gap" "5px" ]
                                    [ case sh.logo |> Maybe.andThen (\l -> Dict.get l spec.assets) of
                                        Just url ->
                                            img [ src url, alt sh.id, style "width" "16px", style "height" "16px", style "border-radius" "4px" ] []

                                        Nothing ->
                                            text ""
                                    , span [ class "badge badge-accent" ] [ text sh.id ]
                                    ]
                            )
                        |> Maybe.withDefault (text "")
            in
            button
                [ class
                    ("tree-row"
                        ++ (if selectedId == n.id then
                                " selected"

                            else
                                ""
                           )
                        ++ (if isDeprecated then
                                " ignored"

                            else
                                ""
                           )
                    )
                , style "padding-left" pad
                , onClick (SelectSpecNode n.id Nothing)
                ]
                [ sharedBadge
                , span [ class "tree-name" ] [ text n.title ]
                , if n.isReworked then
                    span [ class "badge badge-attention" ] [ text "draft" ]

                  else if n.error /= Nothing then
                    span [ class "badge badge-danger" ] [ text "!" ]

                  else if reqCount > 0 then
                    span [ class "mono", style "font-size" "11px", style "color" "var(--fg-subtle)" ]
                        [ text (String.fromInt reqCount) ]

                  else
                    text ""
                ]
                :: List.concatMap (viewOutlineNode (depth + 1) selectedId spec) n.children


viewSpecMainReader : Model -> LoadedSpec -> Html Msg
viewSpecMainReader model spec =
    let
        valuesDict =
            collectAllValues spec
    in
    div [ class "main-column" ]
        [ if List.isEmpty spec.problems then
            text ""

          else
            div [ class "banner banner-danger" ]
                [ div []
                    [ strong []
                        [ text (String.fromInt (List.length spec.problems) ++ " spec problem(s): ") ]
                    , span []
                        [ text
                            (spec.problems
                                |> List.take 2
                                |> List.map (\p -> p.file ++ ": " ++ p.message)
                                |> String.join " | "
                            )
                        ]
                    ]
                , button
                    [ class "btn btn-sm"
                    , onClick (RequestSpecAgentTask "write")
                    ]
                    [ text "Fix with Agent" ]
                ]
        , div [ class "main-scroll padded" ]
            [ div [ class "spec-container" ]
                (case Dict.get model.selectedSpecNode spec.nodes of
                    Nothing ->
                        [ div [ class "empty-state" ]
                            [ h3 [] [ text "Part not found in spec" ]
                            , button [ class "btn", onClick (SelectSpecNode "" Nothing) ] [ text "Back to Spec Index" ]
                            ]
                        ]

                    Just node ->
                        [ if node.id /= "" then
                            viewBreadcrumbTrail spec node

                          else
                            text ""
                        , viewNodeHeader model spec node
                        , viewActiveReworkForm model spec node.id
                        , if node.id == "" then
                            viewRootSearchAndIndex model spec

                          else
                            text ""
                        , viewNodeBody model spec valuesDict node
                        ]
                )
            ]
        ]


viewBreadcrumbTrail : LoadedSpec -> SpecNode -> Html Msg
viewBreadcrumbTrail spec node =
    let
        ancestors nid acc =
            case Dict.get nid spec.nodes of
                Nothing ->
                    acc

                Just n ->
                    case n.parent of
                        Nothing ->
                            n :: acc

                        Just "" ->
                            let
                                rootNode =
                                    Dict.get "" spec.nodes
                            in
                            case rootNode of
                                Just r ->
                                    r :: n :: acc

                                Nothing ->
                                    n :: acc

                        Just pid ->
                            ancestors pid (n :: acc)

        trail =
            ancestors node.id []
    in
    div [ class "spec-trail" ]
        (List.indexedMap
            (\idx item ->
                span [ style "display" "inline-flex", style "align-items" "center", style "gap" "6px" ]
                    [ if idx > 0 then
                        span [] [ text "/" ]

                      else
                        text ""
                    , if item.id == node.id then
                        strong [] [ text item.title ]

                      else
                        button [ class "link-btn", onClick (SelectSpecNode item.id Nothing) ]
                            [ text item.title ]
                    ]
            )
            trail
        )


viewNodeHeader : Model -> LoadedSpec -> SpecNode -> Html Msg
viewNodeHeader _ spec node =
    let
        importRecord =
            Dict.get "" spec.nodes
                |> Maybe.andThen .item
                |> Maybe.map .imports
                |> Maybe.withDefault []
                |> List.filter (\imp -> node.id == imp.at || String.startsWith (imp.at ++ "/") node.id)
                |> List.head
    in
    div [ style "margin-bottom" "18px" ]
        [ case node.item |> Maybe.andThen .shared of
            Just sh ->
                div [ style "display" "flex", style "align-items" "center", style "gap" "8px", style "margin-bottom" "8px", style "flex-wrap" "wrap" ]
                    [ case sh.logo |> Maybe.andThen (\l -> Dict.get l spec.assets) of
                        Just url ->
                            img [ src url, alt sh.id, style "width" "24px", style "height" "24px", style "border-radius" "6px" ] []

                        Nothing ->
                            text ""
                    , span [ class "badge badge-accent" ] [ text ("Shared part · " ++ sh.id) ]
                    , case importRecord of
                        Just imp ->
                            span [ class "mono", style "font-size" "11.5px", style "color" "var(--fg-muted)" ]
                                [ text ("from " ++ imp.from ++ "@" ++ String.left 7 imp.commit) ]

                        Nothing ->
                            text ""
                    ]

            Nothing ->
                text ""
        , case ( node.item |> Maybe.andThen .shared, importRecord ) of
            ( Just _, Just imp ) ->
                if List.isEmpty imp.values && List.isEmpty imp.waived then
                    text ""

                else
                    div [ class "entry-card", style "margin-bottom" "12px", style "font-size" "12.5px" ]
                        ([ div [ style "font-weight" "600", style "margin-bottom" "6px" ]
                            [ text ("Imported from " ++ imp.from ++ " (" ++ String.left 7 imp.commit ++ ")") ]
                         ]
                            ++ List.map
                                (\ov ->
                                    div [ style "margin-top" "4px" ]
                                        [ span [ class "entry-id" ] [ text ov.id ]
                                        , text " overridden: "
                                        , span [ style "color" "var(--fg-muted)" ] [ text ov.reason ]
                                        ]
                                )
                                imp.values
                            ++ List.map
                                (\w ->
                                    div [ style "margin-top" "4px" ]
                                        [ span [ class "badge" ] [ text "waived" ]
                                        , text " "
                                        , span [ class "mono" ] [ text w.ref ]
                                        , text " — "
                                        , span [ style "color" "var(--fg-muted)" ] [ text w.reason ]
                                        ]
                                )
                                imp.waived
                        )

            _ ->
                text ""
        , div [ style "display" "flex", style "align-items" "flex-start", style "justify-content" "space-between", style "gap" "12px", style "flex-wrap" "wrap" ]
            [ div []
                [ div [ style "display" "flex", style "align-items" "center", style "gap" "8px", style "flex-wrap" "wrap" ]
                    [ h1 [ class "spec-title", style "margin-bottom" "2px" ] [ text node.title ]
                    , if (node.item |> Maybe.andThen .layout) == Just "board" then
                        span [ class "badge badge-accent" ] [ text "board" ]

                      else
                        text ""
                    ]
                , case node.item |> Maybe.andThen .summary of
                    Just sumText ->
                        p [ class "spec-summary" ] [ text sumText ]

                    Nothing ->
                        text ""
                , case node.item |> Maybe.map .dependsOn |> Maybe.withDefault [] of
                    [] ->
                        text ""

                    deps ->
                        div [ style "display" "flex", style "gap" "6px", style "flex-wrap" "wrap", style "align-items" "center", style "margin-bottom" "8px" ]
                            (span [ style "font-size" "11.5px", style "color" "var(--fg-muted)" ] [ text "Part depends on:" ]
                                :: List.map (viewRefChip spec) deps
                            )
                ]
            , div [ style "display" "flex", style "gap" "6px", style "align-items" "center", style "flex-wrap" "wrap" ]
                [ if node.isReworked && spec.reworkActive then
                    button [ class "btn btn-sm btn-danger", onClick (RevertReworkItem node.id) ]
                        [ text "Undo part edits" ]

                  else
                    text ""
                , case ( spec.reworkActive, node.item ) of
                    ( True, Just it ) ->
                        button [ class "btn btn-sm", onClick (OpenEditPartForm node.id it) ]
                            [ text "Edit part" ]

                    _ ->
                        text ""
                , case node.file of
                    Just f ->
                        if spec.source == "working" then
                            button [ class "btn btn-sm", onClick (OpenFile f 1) ]
                                [ text ("Open " ++ f) ]

                        else
                            span [ class "mono", style "color" "var(--fg-muted)" ] [ text f ]

                    Nothing ->
                        text ""
                ]
            ]
        , case node.error of
            Just err ->
                div [ class "entry-card weakened" ]
                    [ strong [] [ text "Could not read this file: " ]
                    , text err
                    ]

            Nothing ->
                text ""
        , case node.item |> Maybe.andThen .deprecation of
            Just dep ->
                div [ class "entry-card weakened" ]
                    [ strong [] [ text "Deprecated part: " ]
                    , text dep.reason
                    ]

            Nothing ->
                text ""
        ]


viewRootSearchAndIndex : Model -> LoadedSpec -> Html Msg
viewRootSearchAndIndex model spec =
    let
        results =
            findSpecEntries spec model.specSearchQuery model.specFindTab

        showResults =
            String.trim model.specSearchQuery /= "" || model.specFindTab /= FindAll
    in
    div [ class "entry-card", style "margin-bottom" "22px" ]
        [ Html.form [ onSubmit SubmitSpecSearch, style "display" "flex", style "gap" "8px", style "margin-bottom" "10px" ]
            [ input
                [ class "input"
                , style "flex" "1"
                , placeholder "Search requirements, stories, values, history & deprecations (Enter opens exact id)…"
                , value model.specSearchQuery
                , onInput UpdateSpecSearch
                ]
                []
            , if model.specSearchQuery /= "" then
                button [ class "btn btn-sm", type_ "button", onClick (UpdateSpecSearch "") ] [ text "Clear" ]

              else
                text ""
            ]
        , div [ style "display" "flex", style "gap" "6px", style "flex-wrap" "wrap" ]
            [ findTabBtn model.specFindTab FindAll "Outline"
            , findTabBtn model.specFindTab FindRequirements ("Requirements (" ++ String.fromInt spec.counts.requirements ++ ")")
            , findTabBtn model.specFindTab FindStories ("Stories (" ++ String.fromInt spec.counts.stories ++ ")")
            , findTabBtn model.specFindTab FindValues ("Named values (" ++ String.fromInt spec.counts.values ++ ")")
            , findTabBtn model.specFindTab FindFigures ("Figures (" ++ String.fromInt spec.counts.figures ++ ")")
            , findTabBtn model.specFindTab FindDeprecated ("Dropped (" ++ String.fromInt spec.counts.deprecated ++ ")")
            ]
        , if showResults then
            div [ style "margin-top" "12px", style "max-height" "340px", style "overflow-y" "auto" ]
                (if List.isEmpty results then
                    [ div [ style "padding" "12px", style "color" "var(--fg-muted)" ] [ text "No matching entries." ] ]

                 else
                    List.map
                        (\entry ->
                            button
                                [ class "quick-row"
                                , onClick
                                    (SelectSpecNode entry.nodeId
                                        (if entry.kind == "part" then
                                            Nothing

                                         else
                                            Just entry.id
                                        )
                                    )
                                ]
                                [ div [ style "min-width" "0", style "flex" "1" ]
                                    [ div [ style "display" "flex", style "gap" "6px", style "align-items" "center" ]
                                        [ span [ class "entry-id" ] [ text entry.id ]
                                        , span [ class "badge" ] [ text entry.kind ]
                                        , if entry.deprecated then
                                            span [ class "badge badge-danger" ] [ text "deprecated" ]

                                          else
                                            text ""
                                        , span [ style "font-size" "11.5px", style "color" "var(--fg-muted)" ]
                                            [ text entry.nodeTitle ]
                                        ]
                                    , div [ style "font-size" "12.5px", style "color" "var(--fg)", style "overflow" "hidden", style "text-overflow" "ellipsis", style "white-space" "nowrap" ]
                                        [ text entry.text ]
                                    ]
                                ]
                        )
                        (List.take 100 results)
                )

          else
            text ""
        ]


findTabBtn : SpecFindTab -> SpecFindTab -> String -> Html Msg
findTabBtn active target labelText =
    button
        [ class
            ("btn btn-sm"
                ++ (if active == target then
                        " btn-active"

                    else
                        ""
                   )
            )
        , onClick (SetSpecFindTab target)
        ]
        [ text labelText ]


viewNodeBody : Model -> LoadedSpec -> Dict String SpecValue -> SpecNode -> Html Msg
viewNodeBody model spec valuesDict node =
    case node.item of
        Nothing ->
            viewChildrenSection spec node

        Just item ->
            let
                ( depStories, liveStories ) =
                    List.partition (\s -> s.deprecation /= Nothing) item.stories

                ( depReqs, liveReqs ) =
                    List.partition (\r -> r.deprecation /= Nothing) item.requirements

                ( depVals, liveVals ) =
                    List.partition (\v -> v.deprecation /= Nothing) item.values

                ( depFigs, liveFigs ) =
                    List.partition (\f -> f.deprecation /= Nothing) item.figures

                isBoardLayout =
                    item.layout == Just "board"

                totalDeprecated =
                    List.length depStories + List.length depReqs + List.length depVals + List.length depFigs

                relatedKeys =
                    Dict.get node.id spec.relations |> Maybe.withDefault []

                figuresById =
                    collectAllIdentifiedFigures spec

                partImageGallery =
                    List.filter (\f -> mediaKindForPath f.src == "image" && Dict.member f.src spec.assets) liveFigs
            in
            div []
                [ case item.description of
                    Just desc ->
                        if String.trim desc /= "" then
                            div [ class "spec-prose" ] (renderSpecProse valuesDict desc)

                        else
                            text ""

                    Nothing ->
                        text ""
                , if List.isEmpty item.groundwork then
                    text ""

                  else
                    div [ class "spec-section" ]
                        [ div [ class "spec-section-header" ]
                            [ h2 [ class "spec-section-title" ] [ text "Groundwork" ] ]
                        , p [ style "font-size" "12.5px", style "color" "var(--fg-muted)" ]
                            [ text "What a work must already be like before this shared part is implemented:" ]
                        , div []
                            (List.map
                                (\gw ->
                                    div [ class "entry-card" ]
                                        [ div [] [ text gw.text ]
                                        , if List.isEmpty gw.ways then
                                            text ""

                                          else
                                            ul [ style "margin" "6px 0 0", style "color" "var(--fg-muted)", style "font-size" "12.5px" ]
                                                (List.map (\w -> li [] [ text w ]) gw.ways)
                                        ]
                                )
                                item.groundwork
                            )
                        ]
                , if isBoardLayout then
                    viewBoardSection model spec node.id liveFigs liveVals

                  else
                    text ""
                , viewPartDependencyFlow model spec valuesDict figuresById partImageGallery node.id liveReqs
                , if not (List.isEmpty liveStories) || spec.reworkActive then
                    div [ class "spec-section" ]
                        [ div [ class "spec-section-header" ]
                            [ h2 [ class "spec-section-title" ]
                                [ text ("Stories & intents (" ++ String.fromInt (List.length liveStories) ++ ")") ]
                            , if spec.reworkActive then
                                button [ class "btn btn-sm", onClick (OpenAddStoryForm node.id) ] [ text "+ Add story" ]

                              else
                                text ""
                            ]
                        , div [] (List.map (viewStoryCard model spec node.id) liveStories)
                        ]

                  else
                    text ""
                , if not (List.isEmpty liveReqs) || spec.reworkActive then
                    div [ class "spec-section" ]
                        [ div [ class "spec-section-header" ]
                            [ h2 [ class "spec-section-title" ]
                                [ text ("Requirements (" ++ String.fromInt (List.length liveReqs) ++ ")") ]
                            , if spec.reworkActive then
                                button [ class "btn btn-sm", onClick (OpenAddRequirementForm node.id) ] [ text "+ Add requirement" ]

                              else
                                text ""
                            ]
                        , div [] (List.map (viewRequirementCard model spec valuesDict figuresById node.id) liveReqs)
                        ]

                  else
                    text ""
                , if not (List.isEmpty liveVals) || spec.reworkActive then
                    div [ class "spec-section" ]
                        [ div [ class "spec-section-header" ]
                            [ h2 [ class "spec-section-title" ]
                                [ text ("Named values (" ++ String.fromInt (List.length liveVals) ++ ")") ]
                            , if spec.reworkActive then
                                button [ class "btn btn-sm", onClick (OpenAddValueForm node.id) ] [ text "+ Add value" ]

                              else
                                text ""
                            ]
                        , div [] (List.map (viewValueCard model spec node.id) liveVals)
                        ]

                  else
                    text ""
                , if not isBoardLayout && (not (List.isEmpty liveFigs) || spec.reworkActive) then
                    div [ class "spec-section" ]
                        [ div [ class "spec-section-header" ]
                            [ h2 [ class "spec-section-title" ]
                                [ text ("Figures (" ++ String.fromInt (List.length liveFigs) ++ ")") ]
                            , if spec.reworkActive then
                                button [ class "btn btn-sm", onClick (OpenAddFigureForm node.id) ] [ text "+ Add figure" ]

                              else
                                text ""
                            ]
                        , div [] (List.map (viewFigureCard model spec partImageGallery node.id) liveFigs)
                        ]

                  else
                    text ""
                , if totalDeprecated > 0 then
                    div [ class "spec-section" ]
                        [ button [ class "btn btn-sm", onClick ToggleDeprecatedSection ]
                            [ text
                                (if model.showDeprecatedEntries then
                                    "▾ Hide " ++ String.fromInt totalDeprecated ++ " deprecated entries"

                                 else
                                    "▸ Show " ++ String.fromInt totalDeprecated ++ " deprecated entries (dropped, kept for record)"
                                )
                            ]
                        , if model.showDeprecatedEntries then
                            div [ style "margin-top" "10px", style "opacity" "0.82" ]
                                (List.map (viewStoryCard model spec node.id) depStories
                                    ++ List.map (viewRequirementCard model spec valuesDict figuresById node.id) depReqs
                                    ++ List.map (viewValueCard model spec node.id) depVals
                                    ++ List.map (viewFigureCard model spec [] node.id) depFigs
                                )

                          else
                            text ""
                        ]

                  else
                    text ""
                , if List.isEmpty relatedKeys then
                    text ""

                  else
                    div [ class "spec-section" ]
                        [ div [ class "spec-section-header" ]
                            [ h2 [ class "spec-section-title" ] [ text "Related" ] ]
                        , div [ style "display" "flex", style "gap" "6px", style "flex-wrap" "wrap" ]
                            (List.map (viewRefChip spec) relatedKeys)
                        ]
                , viewChildrenSection spec node
                ]


viewBoardSection : Model -> LoadedSpec -> String -> List SpecFigure -> List SpecValue -> Html Msg
viewBoardSection model spec itemId liveFigs liveVals =
    let
        visualVals =
            List.filter (\v -> v.valueType == "palette" || v.valueType == "color") liveVals

        localFigIds =
            liveFigs |> List.filterMap .id |> Set.fromList

        hasSequencedPanels =
            List.any
                (\f ->
                    List.any
                        (\r -> Set.member (stripRefToEntryId r) localFigIds)
                        f.dependsOn
                )
                liveFigs

        orderedFigs =
            orderFiguresForBoard localFigIds liveFigs

        boardImageGallery =
            orderedFigs
                |> List.map Tuple.second
                |> List.filter (\f -> mediaKindForPath f.src == "image" && Dict.member f.src spec.assets)
    in
    div [ class "spec-section" ]
        [ div [ class "spec-section-header" ]
            [ h2 [ class "spec-section-title" ]
                [ text
                    (if hasSequencedPanels then
                        "Storyboard & reference board ("
                            ++ String.fromInt (List.length liveFigs + List.length visualVals)
                            ++ ")"

                     else
                        "Reference & mood board ("
                            ++ String.fromInt (List.length liveFigs + List.length visualVals)
                            ++ ")"
                    )
                ]
            , if spec.reworkActive then
                div [ style "display" "flex", style "gap" "6px" ]
                    [ button [ class "btn btn-sm", onClick (OpenAddFigureForm itemId) ] [ text "+ Add figure" ]
                    , button [ class "btn btn-sm", onClick (OpenAddValueForm itemId) ] [ text "+ Add palette / color" ]
                    ]

              else
                text ""
            ]
        , if List.isEmpty orderedFigs && List.isEmpty visualVals then
            div [ class "entry-card", style "color" "var(--fg-muted)", style "font-size" "12.5px" ]
                [ text "No live figures or palette/color values on this board yet." ]

          else
            div [ class "spec-board-grid" ]
                (List.map (viewBoardValueTile model spec itemId) visualVals
                    ++ List.indexedMap (viewBoardFigureTile model spec boardImageGallery itemId hasSequencedPanels) orderedFigs
                )
        ]


orderFiguresForBoard : Set String -> List SpecFigure -> List ( Maybe Int, SpecFigure )
orderFiguresForBoard localFigIds figs =
    let
        depMap =
            figs
                |> List.filterMap
                    (\f ->
                        f.id
                            |> Maybe.map
                                (\fid ->
                                    ( fid
                                    , f.dependsOn
                                        |> List.map stripRefToEntryId
                                        |> List.filter (\targetId -> Set.member targetId localFigIds)
                                    )
                                )
                    )
                |> Dict.fromList

        depths =
            computeDagDepths (Set.size localFigIds) depMap

        participates fig =
            case fig.id of
                Nothing ->
                    False

                Just fid ->
                    not (List.isEmpty (Dict.get fid depMap |> Maybe.withDefault []))
                        || List.any (\deps -> List.member fid deps) (Dict.values depMap)
    in
    figs
        |> List.indexedMap
            (\origIdx fig ->
                let
                    stageOpt =
                        if participates fig then
                            fig.id |> Maybe.andThen (\fid -> Dict.get fid depths) |> Maybe.map (\d -> d + 1)

                        else
                            Nothing

                    sortRank =
                        case stageOpt of
                            Just st ->
                                ( 0, st, origIdx )

                            Nothing ->
                                ( 1, 0, origIdx )
                in
                ( sortRank, ( stageOpt, fig ) )
            )
        |> List.sortBy Tuple.first
        |> List.map Tuple.second


viewBoardValueTile : Model -> LoadedSpec -> String -> SpecValue -> Html Msg
viewBoardValueTile model spec itemId val =
    let
        isHi =
            model.highlightedEntryId == Just val.id
    in
    div
        [ class
            ("spec-board-tile"
                ++ (if isHi then
                        " highlighted"

                    else
                        ""
                   )
            )
        ]
        [ div [ class "entry-top", style "margin-bottom" "2px" ]
            [ span [ class "entry-id" ] [ text val.id ]
            , span [ class "badge" ] [ text val.valueType ]
            ]
        , if val.valueType == "palette" then
            div []
                [ viewPaletteStrip True val.listItems
                , if List.isEmpty val.darkList then
                    text ""

                  else
                    div [ style "margin-top" "4px" ]
                        [ div [ style "font-size" "11px", style "color" "var(--fg-muted)", style "margin-bottom" "2px" ] [ text "Dark" ]
                        , viewPaletteStrip True val.darkList
                        ]
                ]

          else
            div [ style "display" "flex", style "gap" "8px", style "align-items" "center" ]
                [ div
                    [ style "height" "28px"
                    , style "flex" "1"
                    , style "border-radius" "6px"
                    , style "border" "1px solid var(--border)"
                    , style "background" val.displayValue
                    ]
                    []
                , span [ class "mono", style "font-size" "11.5px" ] [ text val.displayValue ]
                ]
        , case val.description of
            Just desc ->
                div [ style "font-size" "12px", style "color" "var(--fg-muted)" ] [ text desc ]

            Nothing ->
                text ""
        , if spec.reworkActive then
            div [ style "display" "flex", style "gap" "4px", style "margin-top" "auto" ]
                [ button [ class "btn btn-sm", onClick (OpenReviseValueForm itemId val) ] [ text "Revise" ]
                , button [ class "btn btn-sm", onClick (OpenDeprecateValueForm itemId val) ] [ text "Deprecate" ]
                ]

          else
            text ""
        ]


viewBoardFigureTile : Model -> LoadedSpec -> List SpecFigure -> String -> Bool -> Int -> ( Maybe Int, SpecFigure ) -> Html Msg
viewBoardFigureTile model spec gallery itemId _ _ ( stageOpt, fig ) =
    let
        isHi =
            fig.id /= Nothing && model.highlightedEntryId == fig.id

        relKeys =
            case fig.id of
                Just fid ->
                    Dict.get ("#" ++ fid) spec.relations |> Maybe.withDefault fig.related

                Nothing ->
                    fig.related
    in
    div
        [ class
            ("spec-board-tile"
                ++ (if isHi then
                        " highlighted"

                    else
                        ""
                   )
            )
        ]
        [ div [ class "entry-top", style "margin-bottom" "2px" ]
            [ div [ style "display" "flex", style "gap" "6px", style "align-items" "center", style "flex-wrap" "wrap" ]
                [ case stageOpt of
                    Just stepNum ->
                        span [ class "badge badge-accent" ] [ text ("Panel " ++ String.fromInt stepNum) ]

                    Nothing ->
                        text ""
                , case fig.id of
                    Just fid ->
                        span [ class "entry-id" ] [ text fid ]

                    Nothing ->
                        span [ class "mono", style "font-size" "11px", style "color" "var(--fg-muted)" ] [ text fig.src ]
                ]
            , if spec.reworkActive then
                div [ style "display" "flex", style "gap" "4px" ]
                    [ button [ class "btn btn-sm", onClick (OpenReviseFigureForm itemId fig) ] [ text "Edit" ]
                    , button [ class "btn btn-sm", onClick (OpenDeprecateFigureForm itemId fig) ] [ text "Deprecate" ]
                    ]

              else
                text ""
            ]
        , viewMediaElement spec gallery "spec-board-media" fig
        , case fig.caption of
            Just cap ->
                div [ style "font-size" "12.5px", style "color" "var(--fg)" ] [ text cap ]

            Nothing ->
                text ""
        , if List.isEmpty fig.dependsOn then
            text ""

          else
            div [ style "display" "flex", style "gap" "4px", style "flex-wrap" "wrap", style "align-items" "center" ]
                (span [ style "font-size" "11px", style "color" "var(--fg-muted)" ] [ text "After:" ]
                    :: List.map (viewRefChip spec) fig.dependsOn
                )
        , if List.isEmpty relKeys then
            text ""

          else
            div [ style "display" "flex", style "gap" "4px", style "flex-wrap" "wrap", style "align-items" "center" ]
                (span [ style "font-size" "11px", style "color" "var(--fg-muted)" ] [ text "Touches:" ]
                    :: List.map (viewRefChip spec) relKeys
                )
        ]


viewPartDependencyFlow : Model -> LoadedSpec -> Dict String SpecValue -> Dict String SpecFigure -> List SpecFigure -> String -> List SpecRequirement -> Html Msg
viewPartDependencyFlow model spec valuesDict figuresById partGallery _ liveReqs =
    let
        localReqIds =
            liveReqs |> List.map .id |> Set.fromList

        inPartDepsOf req =
            req.dependsOn
                |> List.map stripRefToEntryId
                |> List.filter (\tid -> Set.member tid localReqIds)

        externalDepsOf req =
            req.dependsOn
                |> List.filter (\raw -> not (Set.member (stripRefToEntryId raw) localReqIds))

        depMap =
            liveReqs
                |> List.map (\r -> ( r.id, inPartDepsOf r ))
                |> Dict.fromList

        referencedLocally =
            Dict.values depMap |> List.concat |> Set.fromList

        participating =
            List.filter
                (\r -> not (List.isEmpty r.dependsOn) || Set.member r.id referencedLocally)
                liveReqs
    in
    if List.isEmpty participating then
        text ""

    else
        let
            depths =
                computeDagDepths (List.length participating) depMap

            maxDepth =
                participating
                    |> List.map (\r -> Dict.get r.id depths |> Maybe.withDefault 0)
                    |> List.maximum
                    |> Maybe.withDefault 0

            stages =
                List.range 0 maxDepth
                    |> List.filterMap
                        (\d ->
                            let
                                atStage =
                                    List.filter
                                        (\r -> (Dict.get r.id depths |> Maybe.withDefault 0) == d)
                                        participating
                            in
                            if List.isEmpty atStage then
                                Nothing

                            else
                                Just ( d + 1, atStage )
                        )

            hasAnyStoryboardMedia =
                List.any (\r -> not (List.isEmpty (linkedFiguresForRequirement spec figuresById r))) participating

            flowImageGallery =
                let
                    fromFlow =
                        stages
                            |> List.concatMap Tuple.second
                            |> List.concatMap (linkedFiguresForRequirement spec figuresById)
                            |> List.filter (\f -> mediaKindForPath f.src == "image" && Dict.member f.src spec.assets)
                            |> dedupeFiguresBySrc
                in
                if List.isEmpty fromFlow then
                    partGallery

                else
                    fromFlow
        in
        div [ class "spec-section" ]
            [ div [ class "spec-section-header" ]
                [ h2 [ class "spec-section-title" ]
                    [ text
                        (if hasAnyStoryboardMedia then
                            "Storyboard & dependency flow (" ++ String.fromInt (List.length participating) ++ ")"

                         else
                            "Dependency flow (" ++ String.fromInt (List.length participating) ++ ")"
                        )
                    ]
                ]
            , div [ class "spec-flow-stages" ]
                (stages
                    |> List.indexedMap
                        (\idx ( stageNum, reqsInStage ) ->
                            let
                                col =
                                    div [ class "spec-flow-stage" ]
                                        [ div [ class "mono", style "font-size" "11px", style "color" "var(--fg-muted)" ]
                                            [ text ("Stage " ++ String.fromInt stageNum) ]
                                        , div [ class "spec-flow-stage-cards" ]
                                            (List.map
                                                (\req ->
                                                    viewFlowBeatCard
                                                        model
                                                        spec
                                                        valuesDict
                                                        flowImageGallery
                                                        (linkedFiguresForRequirement spec figuresById req)
                                                        (inPartDepsOf req)
                                                        (externalDepsOf req)
                                                        req
                                                )
                                                reqsInStage
                                            )
                                        ]
                            in
                            if idx == 0 then
                                [ col ]

                            else
                                [ div [ class "spec-flow-arrow" ] [ text "→" ], col ]
                        )
                    |> List.concat
                )
            ]


viewFlowBeatCard : Model -> LoadedSpec -> Dict String SpecValue -> List SpecFigure -> List SpecFigure -> List String -> List String -> SpecRequirement -> Html Msg
viewFlowBeatCard model spec valuesDict gallery linkedFigs localDeps extDeps req =
    let
        isHi =
            model.highlightedEntryId == Just req.id
    in
    div
        [ class
            ("spec-flow-node"
                ++ (if isHi then
                        " highlighted"

                    else
                        ""
                   )
            )
        ]
        ([ case List.head linkedFigs of
            Just fig ->
                viewMediaElement spec gallery "spec-flow-thumb" fig

            Nothing ->
                text ""
         , div [ style "display" "flex", style "justify-content" "space-between", style "align-items" "center", style "gap" "6px" ]
            [ button
                [ class "link-btn entry-id"
                , onClick (SelectSpecNode model.selectedSpecNode (Just req.id))
                ]
                [ text req.id ]
            , if not (List.isEmpty localDeps) then
                span [ class "mono", style "font-size" "10.5px", style "color" "var(--fg-muted)" ]
                    [ text ("after " ++ String.join ", " (List.map (\d -> "#" ++ d) localDeps)) ]

              else
                text ""
            ]
         , div [ style "font-size" "12.5px", style "line-height" "1.4" ]
            (renderBackticks valuesDict req.text)
         ]
            ++ (if List.isEmpty extDeps then
                    []

                else
                    [ div [ style "display" "flex", style "gap" "4px", style "flex-wrap" "wrap", style "align-items" "center", style "margin-top" "2px" ]
                        (span [ style "font-size" "10.5px", style "color" "var(--fg-muted)" ] [ text "Requires:" ]
                            :: List.map (viewRefChip spec) extDeps
                        )
                    ]
               )
        )


computeDagDepths : Int -> Dict String (List String) -> Dict String Int
computeDagDepths maxRounds depMap =
    let
        initial =
            Dict.map (\_ _ -> 0) depMap

        relaxRound _ curDepths =
            Dict.map
                (\nodeId deps ->
                    let
                        bestParent =
                            deps
                                |> List.filterMap (\p -> Dict.get p curDepths)
                                |> List.map (\d -> d + 1)
                                |> List.maximum
                                |> Maybe.withDefault 0
                    in
                    Basics.max (Dict.get nodeId curDepths |> Maybe.withDefault 0) bestParent
                )
                depMap
    in
    List.foldl relaxRound initial (List.range 1 (Basics.max 1 maxRounds))


stripRefToEntryId : String -> String
stripRefToEntryId rawRef =
    let
        afterHash =
            case String.split "#" rawRef of
                [ _, frag ] ->
                    frag

                _ ->
                    rawRef
    in
    afterHash |> String.split "@" |> List.head |> Maybe.withDefault afterHash


collectAllIdentifiedFigures : LoadedSpec -> Dict String SpecFigure
collectAllIdentifiedFigures spec =
    spec.nodes
        |> Dict.values
        |> List.concatMap (\n -> n.item |> Maybe.map .figures |> Maybe.withDefault [])
        |> List.filter (\f -> f.deprecation == Nothing)
        |> List.filterMap (\f -> f.id |> Maybe.map (\fid -> ( fid, f )))
        |> Dict.fromList


linkedFiguresForRequirement : LoadedSpec -> Dict String SpecFigure -> SpecRequirement -> List SpecFigure
linkedFiguresForRequirement spec figuresById req =
    let
        relForReq =
            Dict.get ("#" ++ req.id) spec.relations |> Maybe.withDefault []

        candidateIds =
            (req.related ++ req.dependsOn ++ relForReq)
                |> List.map stripRefToEntryId
    in
    candidateIds
        |> List.filterMap (\cid -> Dict.get cid figuresById)
        |> dedupeFiguresBySrc


dedupeFiguresBySrc : List SpecFigure -> List SpecFigure
dedupeFiguresBySrc figs =
    let
        step fig ( seen, acc ) =
            if Set.member fig.src seen then
                ( seen, acc )

            else
                ( Set.insert fig.src seen, fig :: acc )
    in
    figs |> List.foldl step ( Set.empty, [] ) |> Tuple.second |> List.reverse


viewStoryCard : Model -> LoadedSpec -> String -> SpecStory -> Html Msg
viewStoryCard model spec itemId st =
    let
        isHi =
            model.highlightedEntryId == Just st.id
    in
    div
        [ class
            ("entry-card"
                ++ (if isHi then
                        " highlighted"

                    else
                        ""
                   )
            )
        ]
        [ div [ class "entry-top" ]
            [ div [ style "display" "flex", style "gap" "6px", style "align-items" "center" ]
                [ span [ class "entry-id" ] [ text st.id ]
                , if st.text /= Nothing then
                    span [ class "badge" ] [ text "intent" ]

                  else
                    text ""
                , case st.deprecation of
                    Just _ ->
                        span [ class "badge badge-danger" ] [ text "deprecated" ]

                    Nothing ->
                        text ""
                ]
            , if spec.reworkActive && st.deprecation == Nothing then
                div [ style "display" "flex", style "gap" "4px" ]
                    [ button [ class "btn btn-sm", onClick (OpenReviseStoryForm itemId st) ] [ text "Revise" ]
                    , button [ class "btn btn-sm", onClick (OpenDeprecateStoryForm itemId st) ] [ text "Deprecate" ]
                    ]

              else
                text ""
            ]
        , div [] [ text (formatStorySentence st) ]
        , case st.deprecation of
            Just dep ->
                div [ style "margin-top" "6px", style "font-size" "12px", style "color" "var(--danger)" ]
                    [ strong [] [ text "Dropped: " ], text dep.reason ]

            Nothing ->
                text ""
        , if List.isEmpty st.requirements then
            text ""

          else
            div [ style "margin-top" "8px", style "display" "flex", style "gap" "6px", style "flex-wrap" "wrap", style "align-items" "center" ]
                (span [ style "font-size" "11.5px", style "color" "var(--fg-muted)" ] [ text "Made true by:" ]
                    :: List.map (viewRefChip spec) st.requirements
                )
        ]


viewRequirementCard : Model -> LoadedSpec -> Dict String SpecValue -> Dict String SpecFigure -> String -> SpecRequirement -> Html Msg
viewRequirementCard model spec valuesDict _ itemId req =
    let
        isHi =
            model.highlightedEntryId == Just req.id

        lvl =
            Maybe.withDefault "must" req.level

        ver =
            Maybe.withDefault 1 req.version

        histOpen =
            Set.member req.id model.expandedHistories

        relKeys =
            Dict.get ("#" ++ req.id) spec.relations |> Maybe.withDefault []
    in
    div
        [ class
            ("entry-card"
                ++ (if isHi then
                        " highlighted"

                    else
                        ""
                   )
            )
        ]
        [ div [ class "entry-top" ]
            [ div [ style "display" "flex", style "gap" "6px", style "align-items" "center", style "flex-wrap" "wrap" ]
                [ span [ class "entry-id" ] [ text req.id ]
                , span
                    [ class
                        (case lvl of
                            "must" ->
                                "badge badge-accent"

                            "should" ->
                                "badge badge-attention"

                            _ ->
                                "badge"
                        )
                    ]
                    [ text lvl ]
                , if ver > 1 || not (List.isEmpty req.history) then
                    button [ class "btn btn-sm", onClick (ToggleRequirementHistory req.id) ]
                        [ text
                            ("v"
                                ++ String.fromInt ver
                                ++ (if histOpen then
                                        " ▾"

                                    else
                                        " ▸"
                                   )
                            )
                        ]

                  else
                    text ""
                , case req.deprecation of
                    Just _ ->
                        span [ class "badge badge-danger" ] [ text "deprecated" ]

                    Nothing ->
                        text ""
                ]
            , if spec.reworkActive && req.deprecation == Nothing then
                div [ style "display" "flex", style "gap" "4px" ]
                    [ button [ class "btn btn-sm", onClick (OpenReviseRequirementForm itemId req) ] [ text "Revise" ]
                    , button [ class "btn btn-sm", onClick (OpenDeprecateRequirementForm itemId req) ] [ text "Deprecate" ]
                    ]

              else
                text ""
            ]
        , div [ class "spec-prose" ] (renderSpecProse valuesDict req.text)
        , case req.deprecation of
            Just dep ->
                div [ style "margin-top" "6px", style "font-size" "12px", style "color" "var(--danger)" ]
                    [ strong [] [ text "Dropped: " ]
                    , text dep.reason
                    , if List.isEmpty dep.replacedBy then
                        text ""

                      else
                        span [ style "margin-left" "6px" ]
                            (text "Replaced by: " :: List.map (viewRefChip spec) dep.replacedBy)
                    ]

            Nothing ->
                text ""
        , if histOpen && not (List.isEmpty req.history) then
            div [ style "margin-top" "10px", style "padding-top" "8px", style "border-top" "1px solid var(--border-muted)" ]
                (List.map
                    (\h ->
                        div [ style "font-size" "12px", style "margin-bottom" "8px", style "color" "var(--fg-muted)" ]
                            [ div [ class "mono", style "font-weight" "700" ]
                                [ text
                                    ("v"
                                        ++ String.fromInt h.version
                                        ++ (h.date |> Maybe.map (\d -> " · " ++ d) |> Maybe.withDefault "")
                                    )
                                ]
                            , div [ style "color" "var(--fg)" ] [ text h.text ]
                            , div [] [ strong [] [ text "Why changed: " ], text h.reason ]
                            ]
                    )
                    (List.reverse req.history)
                )

          else
            text ""
        , if List.isEmpty req.dependsOn then
            text ""

          else
            div [ style "margin-top" "8px", style "display" "flex", style "gap" "6px", style "flex-wrap" "wrap", style "align-items" "center" ]
                (span [ style "font-size" "11.5px", style "color" "var(--fg-muted)" ] [ text "Depends on:" ]
                    :: List.map (viewRefChip spec) req.dependsOn
                )
        , if List.isEmpty relKeys then
            text ""

          else
            div [ style "margin-top" "8px", style "display" "flex", style "gap" "6px", style "flex-wrap" "wrap", style "align-items" "center" ]
                (span [ style "font-size" "11.5px", style "color" "var(--fg-muted)" ] [ text "Touches:" ]
                    :: List.map (viewRefChip spec) relKeys
                )
        ]


viewValueCard : Model -> LoadedSpec -> String -> SpecValue -> Html Msg
viewValueCard model spec itemId val =
    let
        isHi =
            model.highlightedEntryId == Just val.id
    in
    div
        [ class
            ("entry-card"
                ++ (if isHi then
                        " highlighted"

                    else
                        ""
                   )
            )
        ]
        [ div [ class "entry-top" ]
            [ div [ style "display" "flex", style "gap" "8px", style "align-items" "center", style "flex-wrap" "wrap" ]
                [ span [ class "entry-id" ] [ text val.id ]
                , span [ class "badge" ] [ text val.valueType ]
                , viewTypedValuePreview val
                , case val.deprecation of
                    Just _ ->
                        span [ class "badge badge-danger" ] [ text "deprecated" ]

                    Nothing ->
                        text ""
                ]
            , if spec.reworkActive && val.deprecation == Nothing then
                div [ style "display" "flex", style "gap" "4px" ]
                    [ button [ class "btn btn-sm", onClick (OpenReviseValueForm itemId val) ] [ text "Revise" ]
                    , button [ class "btn btn-sm", onClick (OpenDeprecateValueForm itemId val) ] [ text "Deprecate" ]
                    ]

              else
                text ""
            ]
        , case val.description of
            Just desc ->
                div [ style "font-size" "12.5px", style "color" "var(--fg-muted)" ] [ text desc ]

            Nothing ->
                text ""
        , if List.isEmpty val.history then
            text ""

          else
            div [ style "margin-top" "6px", style "font-size" "12px", style "color" "var(--fg-muted)" ]
                (List.map
                    (\vh ->
                        div []
                            [ text ("Was " ++ vh.displayValue ++ " — " ++ vh.reason) ]
                    )
                    (List.reverse val.history)
                )
        ]


viewPaletteStrip : Bool -> List String -> Html msg
viewPaletteStrip large hexColors =
    span
        [ class
            ("palette-strip"
                ++ (if large then
                        " palette-strip-lg"

                    else
                        ""
                   )
            )
        ]
        (List.map
            (\hex ->
                span
                    [ class "palette-chip"
                    , style "background" hex
                    , title hex
                    ]
                    []
            )
            hexColors
        )


viewTypedValuePreview : SpecValue -> Html msg
viewTypedValuePreview val =
    case val.valueType of
        "color" ->
            span [ style "display" "inline-flex", style "align-items" "center", style "gap" "6px" ]
                [ span [ class "color-swatch", style "background" val.displayValue, title ("Light: " ++ val.displayValue) ] []
                , span [ class "mono" ] [ text val.displayValue ]
                , case val.dark of
                    Just d ->
                        span [ style "display" "inline-flex", style "align-items" "center", style "gap" "4px" ]
                            [ text "/ dark"
                            , span [ class "color-swatch", style "background" d, title ("Dark: " ++ d) ] []
                            , span [ class "mono" ] [ text d ]
                            ]

                    Nothing ->
                        text ""
                ]

        "palette" ->
            span [ style "display" "inline-flex", style "align-items" "center", style "gap" "8px", style "flex-wrap" "wrap" ]
                [ viewPaletteStrip False val.listItems
                , span [ class "mono", style "font-size" "11.5px" ] [ text (String.join " · " val.listItems) ]
                , if List.isEmpty val.darkList then
                    text ""

                  else
                    span [ style "display" "inline-flex", style "align-items" "center", style "gap" "6px" ]
                        [ text "/ dark"
                        , viewPaletteStrip False val.darkList
                        ]
                ]

        "dimension" ->
            span [ style "display" "inline-flex", style "align-items" "center", style "gap" "8px" ]
                [ span [ class "mono" ] [ text val.displayValue ]
                , span [ class "dimension-bar", style "width" val.displayValue ] []
                ]

        "font" ->
            span [ style "font-family" val.displayValue ]
                [ text ("AaBbCc · " ++ val.displayValue) ]

        "list" ->
            span [ style "display" "inline-flex", style "gap" "4px", style "flex-wrap" "wrap" ]
                (List.map (\it -> span [ class "badge mono" ] [ text it ]) val.listItems)

        _ ->
            span [ class "mono" ]
                [ text
                    (val.displayValue
                        ++ (val.unit |> Maybe.map (\u -> " " ++ u) |> Maybe.withDefault "")
                    )
                ]


mediaKindForPath : String -> String
mediaKindForPath path =
    let
        low =
            String.toLower path
    in
    if
        String.endsWith ".mp3" low
            || String.endsWith ".ogg" low
            || String.endsWith ".opus" low
            || String.endsWith ".wav" low
            || String.endsWith ".m4a" low
            || String.endsWith ".aac" low
            || String.endsWith ".flac" low
    then
        "audio"

    else if String.endsWith ".mp4" low || String.endsWith ".webm" low then
        "video"

    else
        "image"


viewMediaElement : LoadedSpec -> List SpecFigure -> String -> SpecFigure -> Html Msg
viewMediaElement spec gallery mediaClass fig =
    case Dict.get fig.src spec.assets of
        Just dataUrl ->
            case mediaKindForPath fig.src of
                "audio" ->
                    node "atlas-audio"
                        [ attribute "data-src" dataUrl
                        , attribute "data-label" fig.src
                        ]
                        []

                "video" ->
                    node "atlas-video"
                        [ attribute "data-src" dataUrl
                        , attribute "data-label" fig.src
                        , attribute "data-class" mediaClass
                        ]
                        []

                _ ->
                    button
                        [ type_ "button"
                        , class "spec-figure-zoomable"
                        , onClick (OpenSpecLightbox fig gallery)
                        , title "Click to view full screen"
                        ]
                        [ img
                            [ src dataUrl
                            , alt (Maybe.withDefault fig.src fig.alt)
                            , class mediaClass
                            , style "max-width" "100%"
                            , style "border-radius" "6px"
                            ]
                            []
                        , span [ class "spec-figure-zoom-badge" ] [ text "⤢ Full screen" ]
                        ]

        Nothing ->
            div [ class "mono", style "color" "var(--fg-muted)", style "font-size" "12px", style "padding" "8px", style "background" "var(--bg-inset)", style "border-radius" "6px" ]
                [ text ("Asset (" ++ mediaKindForPath fig.src ++ "): .spec/" ++ fig.src) ]


viewFigureCard : Model -> LoadedSpec -> List SpecFigure -> String -> SpecFigure -> Html Msg
viewFigureCard model spec gallery itemId fig =
    let
        isHi =
            fig.id /= Nothing && model.highlightedEntryId == fig.id

        relKeys =
            case fig.id of
                Just fid ->
                    Dict.get ("#" ++ fid) spec.relations |> Maybe.withDefault fig.related

                Nothing ->
                    fig.related
    in
    div
        [ class
            ("entry-card"
                ++ (if isHi then
                        " highlighted"

                    else
                        ""
                   )
            )
        ]
        [ div [ class "entry-top" ]
            [ div [ style "display" "flex", style "gap" "6px", style "align-items" "center", style "flex-wrap" "wrap" ]
                [ case fig.id of
                    Just fid ->
                        span [ class "entry-id" ] [ text fid ]

                    Nothing ->
                        text ""
                , span [ class "badge" ] [ text (mediaKindForPath fig.src) ]
                , span [ class "mono", style "font-size" "11.5px", style "color" "var(--fg-muted)" ] [ text fig.src ]
                , case fig.deprecation of
                    Just _ ->
                        span [ class "badge badge-danger" ] [ text "deprecated" ]

                    Nothing ->
                        text ""
                ]
            , if spec.reworkActive && fig.deprecation == Nothing then
                div [ style "display" "flex", style "gap" "4px" ]
                    [ button [ class "btn btn-sm", onClick (OpenReviseFigureForm itemId fig) ] [ text "Edit" ]
                    , button [ class "btn btn-sm", onClick (OpenDeprecateFigureForm itemId fig) ] [ text "Deprecate" ]
                    ]

              else
                text ""
            ]
        , viewMediaElement spec gallery "" fig
        , case fig.caption of
            Just cap ->
                div [ style "margin-top" "6px", style "font-size" "12.5px", style "color" "var(--fg-muted)" ] [ text cap ]

            Nothing ->
                text ""
        , case fig.deprecation of
            Just dep ->
                div [ style "margin-top" "6px", style "font-size" "12px", style "color" "var(--danger)" ]
                    [ strong [] [ text "Dropped: " ]
                    , text dep.reason
                    , if List.isEmpty dep.replacedBy then
                        text ""

                      else
                        span [ style "margin-left" "6px" ]
                            (text "Replaced by: " :: List.map (viewRefChip spec) dep.replacedBy)
                    ]

            Nothing ->
                text ""
        , if List.isEmpty fig.dependsOn then
            text ""

          else
            div [ style "margin-top" "8px", style "display" "flex", style "gap" "6px", style "flex-wrap" "wrap", style "align-items" "center" ]
                (span [ style "font-size" "11.5px", style "color" "var(--fg-muted)" ] [ text "Depends on:" ]
                    :: List.map (viewRefChip spec) fig.dependsOn
                )
        , if List.isEmpty relKeys then
            text ""

          else
            div [ style "margin-top" "8px", style "display" "flex", style "gap" "6px", style "flex-wrap" "wrap", style "align-items" "center" ]
                (span [ style "font-size" "11.5px", style "color" "var(--fg-muted)" ] [ text "Touches:" ]
                    :: List.map (viewRefChip spec) relKeys
                )
        ]


viewChildrenSection : LoadedSpec -> SpecNode -> Html Msg
viewChildrenSection spec node =
    if List.isEmpty node.children then
        text ""

    else
        div [ class "spec-section" ]
            [ div [ class "spec-section-header" ]
                [ h2 [ class "spec-section-title" ]
                    [ text
                        (if node.id == "" then
                            "Parts in this specification"

                         else
                            "In this part"
                        )
                    ]
                ]
            , div []
                (List.filterMap
                    (\cid ->
                        Dict.get cid spec.nodes
                            |> Maybe.map
                                (\child ->
                                    button
                                        [ class "entry-card"
                                        , style "width" "100%"
                                        , style "text-align" "left"
                                        , style "cursor" "pointer"
                                        , onClick (SelectSpecNode child.id Nothing)
                                        ]
                                        [ div [ class "entry-top" ]
                                            [ strong [ style "font-size" "14px" ] [ text child.title ]
                                            , span [ class "mono", style "color" "var(--fg-muted)" ] [ text child.id ]
                                            ]
                                        , case child.item |> Maybe.andThen .summary of
                                            Just s ->
                                                div [ style "color" "var(--fg-muted)", style "font-size" "12.5px" ] [ text s ]

                                            Nothing ->
                                                text ""
                                        ]
                                )
                    )
                    node.children
                )
            ]


viewRefChip : LoadedSpec -> String -> Html Msg
viewRefChip spec rawRef =
    let
        ( partPart, fragOpt ) =
            case String.split "#" rawRef of
                [ p, f ] ->
                    ( p, Just ( f |> String.split "@" |> List.head |> Maybe.withDefault f ) )

                _ ->
                    ( rawRef, Nothing )

        targetNodeId =
            case fragOpt of
                Nothing ->
                    partPart

                Just eid ->
                    if partPart /= "" then
                        partPart

                    else
                        findOwnerNodeOfEntry spec eid |> Maybe.withDefault ""
    in
    button
        [ class "badge mono"
        , style "cursor" "pointer"
        , style "color" "var(--accent)"
        , onClick (SelectSpecNode targetNodeId fragOpt)
        ]
        [ text rawRef ]


findOwnerNodeOfEntry : LoadedSpec -> String -> Maybe String
findOwnerNodeOfEntry spec entryId =
    spec.nodes
        |> Dict.values
        |> List.filter
            (\n ->
                case n.item of
                    Nothing ->
                        False

                    Just it ->
                        List.any (\r -> r.id == entryId) it.requirements
                            || List.any (\s -> s.id == entryId) it.stories
                            || List.any (\v -> v.id == entryId) it.values
                            || List.any (\f -> f.id == Just entryId) it.figures
            )
        |> List.head
        |> Maybe.map .id



-- PLAIN TEXT PROSE WITH INLINE NAMED VALUE PREVIEWS
-- Spec: charter.SPC-11, charter.SPC-13, charter.SPC-14, charter.SPC-15, charter.SPC-16, charter.SPC-24, charter.SPC-27


renderSpecProse : Dict String SpecValue -> String -> List (Html msg)
renderSpecProse valuesDict raw =
    let
        lines =
            String.lines raw

        step line ( curPara, curList, blocks ) =
            let
                trimmed =
                    String.trim line
            in
            if trimmed == "" then
                ( [], [], flushBlocks valuesDict curPara curList blocks )

            else if String.startsWith "- " trimmed then
                let
                    flushedPara =
                        if List.isEmpty curPara then
                            blocks

                        else
                            flushBlocks valuesDict curPara [] blocks
                in
                ( [], String.dropLeft 2 trimmed :: curList, flushedPara )

            else if not (List.isEmpty curList) then
                ( [ trimmed ], [], flushBlocks valuesDict [] curList blocks )

            else
                ( trimmed :: curPara, [], blocks )

        ( lastP, lastL, accBlocks ) =
            List.foldl step ( [], [], [] ) lines
    in
    List.reverse (flushBlocks valuesDict lastP lastL accBlocks)


flushBlocks : Dict String SpecValue -> List String -> List String -> List (Html msg) -> List (Html msg)
flushBlocks valuesDict revPara revList acc =
    let
        withPara =
            if List.isEmpty revPara then
                acc

            else
                p [] (renderBackticks valuesDict (String.join " " (List.reverse revPara))) :: acc
    in
    if List.isEmpty revList then
        withPara

    else
        ul []
            (List.map
                (\liText -> li [] (renderBackticks valuesDict liText))
                (List.reverse revList)
            )
            :: withPara


renderBackticks : Dict String SpecValue -> String -> List (Html msg)
renderBackticks valuesDict textLine =
    String.split "`" textLine
        |> List.indexedMap
            (\idx segment ->
                if modBy 2 idx == 0 then
                    text segment

                else
                    case Dict.get segment valuesDict of
                        Just val ->
                            span []
                                [ code [ class "spec-code-chip" ] [ text segment ]
                                , span [ class "inline-val-preview" ]
                                    [ if val.valueType == "color" then
                                        span [ class "color-swatch", style "background" val.displayValue ] []

                                      else if val.valueType == "palette" then
                                        viewPaletteStrip False val.listItems

                                      else
                                        text ""
                                    , if val.valueType == "palette" then
                                        span [ class "mono" ] [ text (String.fromInt (List.length val.listItems) ++ " colors") ]

                                      else
                                        span [ class "mono" ]
                                            [ text
                                                (val.displayValue
                                                    ++ (val.unit |> Maybe.map (\u -> " " ++ u) |> Maybe.withDefault "")
                                                )
                                            ]
                                    ]
                                ]

                        Nothing ->
                            code [ class "spec-code-chip" ] [ text segment ]
            )


collectAllValues : LoadedSpec -> Dict String SpecValue
collectAllValues spec =
    spec.nodes
        |> Dict.values
        |> List.concatMap (\n -> n.item |> Maybe.map .values |> Maybe.withDefault [])
        |> List.map (\v -> ( v.id, v ))
        |> Dict.fromList



-- SPEC COMPARE VIEW
-- Spec: charter.CHG-1, charter.CHG-2, charter.CHG-3, charter.CHG-4, charter.CHG-5


viewSpecComparePane : Model -> LoadedSpec -> List String -> Html Msg
viewSpecComparePane model spec branches =
    let
        sources =
            [ ( "HEAD", "Git HEAD" )
            , ( "working", "Working tree (.spec)" )
            ]
                ++ (if not (List.isEmpty spec.reworkedIds) then
                        [ ( "rework", "Rework draft" ) ]

                    else
                        []
                   )
                ++ List.map (\b -> ( b, "Branch: " ++ b )) branches
    in
    div [ class "main-column" ]
        [ div [ class "main-header" ]
            [ div [ style "display" "flex", style "align-items" "center", style "gap" "8px", style "flex-wrap" "wrap" ]
                [ span [ style "font-weight" "600" ] [ text "Base:" ]
                , select [ class "select", value model.specCompareBase, onInput SetSpecCompareBase ]
                    (List.map (\( v, lbl ) -> option [ value v ] [ text lbl ]) sources)
                , span [ style "font-weight" "600" ] [ text "Target:" ]
                , select [ class "select", value model.specCompareTarget, onInput SetSpecCompareTarget ]
                    (List.map (\( v, lbl ) -> option [ value v ] [ text lbl ]) sources)
                , button [ class "btn btn-sm btn-primary", onClick RunSpecComparison ]
                    [ text "Compare" ]
                ]
            ]
        , div [ class "main-scroll padded" ]
            [ div [ class "spec-container" ]
                [ case model.specComparison of
                    Nothing ->
                        div [ class "empty-state" ]
                            [ h3 [] [ text "Compare two versions of .spec" ]
                            , p [] [ text "Pick a base and target above and click Compare to see semantic item, story, requirement and value differences." ]
                            ]

                    Just diff ->
                        SpecDiffView.viewSpecDiff
                            { diff = diff
                            , activeFilter = model.specCompareFilter
                            , onFilter = SetSpecCompareFilter
                            , expandedUnchanged = model.expandedUnchangedReqs
                            , onToggleUnchanged = ToggleUnchangedReqs
                            , onOpenInSpec =
                                \itemId entryOpt ->
                                    SelectSpecNode itemId entryOpt
                            }
                ]
            ]
        ]



-- REWORK FORMS & REVIEW MODAL
-- Spec: charter.RWK-1, charter.RWK-2, charter.RWK-3, charter.RWK-6, charter.RWK-4, SRW-5


viewActiveReworkForm : Model -> LoadedSpec -> String -> Html Msg
viewActiveReworkForm model _ currentNodeId =
    case model.reworkForm of
        NoReworkForm ->
            text ""

        ReviewReworkModal _ ->
            text ""

        EditPartForm f ->
            if f.itemId /= currentNodeId then
                text ""

            else
                Html.form [ class "rework-form-card", onSubmit SubmitReworkForm ]
                    [ strong [] [ text "Edit Part" ]
                    , formInput "Title" f.title (\v -> UpdateReworkForm (EditPartForm { f | title = v }))
                    , formInput "One-line summary" f.summary (\v -> UpdateReworkForm (EditPartForm { f | summary = v }))
                    , div [ class "form-row" ]
                        [ span [ class "form-label" ] [ text "Layout" ]
                        , select [ class "select", value f.layout, onInput (\v -> UpdateReworkForm (EditPartForm { f | layout = v })) ]
                            [ option [ value "document" ] [ text "document (standard outline & sections)" ]
                            , option [ value "board" ] [ text "board (mood / reference / storyboard grid)" ]
                            ]
                        ]
                    , formTextarea "Description (plain text)" f.description (\v -> UpdateReworkForm (EditPartForm { f | description = v }))
                    , formInput "Depends on (comma-separated, e.g. story/act-1, #QST-1)" f.dependsOnText (\v -> UpdateReworkForm (EditPartForm { f | dependsOnText = v }))
                    , formInput "Related ids (comma-separated, e.g. #APP-1, git)" f.relatedText (\v -> UpdateReworkForm (EditPartForm { f | relatedText = v }))
                    , label [ style "display" "flex", style "align-items" "center", style "gap" "6px" ]
                        [ input [ type_ "checkbox", checked f.deprecated, onCheck (\c -> UpdateReworkForm (EditPartForm { f | deprecated = c })) ] []
                        , text "Deprecate this part"
                        ]
                    , if f.deprecated then
                        formInput "Why is this part deprecated? (required)" f.deprecationReason (\v -> UpdateReworkForm (EditPartForm { f | deprecationReason = v }))

                      else
                        text ""
                    , formButtons (String.trim f.title /= "" && (not f.deprecated || String.trim f.deprecationReason /= ""))
                    ]

        AddPartForm f ->
            if f.parentId /= currentNodeId then
                text ""

            else
                Html.form [ class "rework-form-card", onSubmit SubmitReworkForm ]
                    [ strong []
                        [ text
                            ("Add New Part"
                                ++ (if f.parentId == "" then
                                        " at root"

                                    else
                                        " under " ++ f.parentId
                                   )
                            )
                        ]
                    , formInput "Part slug (e.g. visuals/ashlands or story/act-1)" f.slug (\v -> UpdateReworkForm (AddPartForm { f | slug = v }))
                    , formInput "Title" f.title (\v -> UpdateReworkForm (AddPartForm { f | title = v }))
                    , formInput "One-line summary" f.summary (\v -> UpdateReworkForm (AddPartForm { f | summary = v }))
                    , div [ class "form-row" ]
                        [ span [ class "form-label" ] [ text "Layout" ]
                        , select [ class "select", value f.layout, onInput (\v -> UpdateReworkForm (AddPartForm { f | layout = v })) ]
                            [ option [ value "document" ] [ text "document (standard outline & sections)" ]
                            , option [ value "board" ] [ text "board (mood / reference / storyboard grid)" ]
                            ]
                        ]
                    , formTextarea "Description" f.description (\v -> UpdateReworkForm (AddPartForm { f | description = v }))
                    , formButtons (String.trim f.slug /= "" && String.trim f.title /= "")
                    ]

        AddRequirementForm f ->
            if f.itemId /= currentNodeId then
                text ""

            else
                Html.form [ class "rework-form-card", onSubmit SubmitReworkForm ]
                    [ strong [] [ text "Add Requirement" ]
                    , div [ style "display" "flex", style "gap" "8px" ]
                        [ div [ style "flex" "1" ]
                            [ formInput "Unique ID" f.reqId (\v -> UpdateReworkForm (AddRequirementForm { f | reqId = v })) ]
                        , div [ class "form-row" ]
                            [ span [ class "form-label" ] [ text "Level" ]
                            , select [ class "select", value f.level, onInput (\v -> UpdateReworkForm (AddRequirementForm { f | level = v })) ]
                                [ option [ value "must" ] [ text "must" ]
                                , option [ value "should" ] [ text "should" ]
                                , option [ value "may" ] [ text "may" ]
                                ]
                            ]
                        ]
                    , formTextarea "Checkable statement (1-2 sentences)" f.text (\v -> UpdateReworkForm (AddRequirementForm { f | text = v }))
                    , formInput "Depends on (optional, comma-separated #IDs or parts)" f.dependsOnText (\v -> UpdateReworkForm (AddRequirementForm { f | dependsOnText = v }))
                    , formButtons (String.trim f.reqId /= "" && String.trim f.text /= "")
                    ]

        ReviseRequirementForm f ->
            if f.itemId /= currentNodeId then
                text ""

            else
                Html.form [ class "rework-form-card", onSubmit SubmitReworkForm ]
                    [ strong [] [ text ("Revise Requirement " ++ f.original.id) ]
                    , formTextarea "Statement" f.text (\v -> UpdateReworkForm (ReviseRequirementForm { f | text = v }))
                    , div [ class "form-row" ]
                        [ span [ class "form-label" ] [ text "Level" ]
                        , select [ class "select", value f.level, onInput (\v -> UpdateReworkForm (ReviseRequirementForm { f | level = v })) ]
                            [ option [ value "must" ] [ text "must" ]
                            , option [ value "should" ] [ text "should" ]
                            , option [ value "may" ] [ text "may" ]
                            ]
                        ]
                    , formInput "Depends on (comma-separated, e.g. #ACT1-1, #MOV-sprint)" f.dependsOnText (\v -> UpdateReworkForm (ReviseRequirementForm { f | dependsOnText = v }))
                    , formInput "Related pointers (comma-separated, e.g. #FIG-1, #GIT-1)" f.relatedText (\v -> UpdateReworkForm (ReviseRequirementForm { f | relatedText = v }))
                    , label [ style "display" "flex", style "align-items" "center", style "gap" "6px" ]
                        [ input [ type_ "checkbox", checked f.meaningChanged, onCheck (\c -> UpdateReworkForm (ReviseRequirementForm { f | meaningChanged = c })) ] []
                        , text "Meaning or level changed (bumps version and records history)"
                        ]
                    , if f.meaningChanged then
                        formInput "Why did this requirement change? (required for new version)" f.reason (\v -> UpdateReworkForm (ReviseRequirementForm { f | reason = v }))

                      else
                        text ""
                    , formButtons (String.trim f.text /= "" && (not f.meaningChanged || String.trim f.reason /= ""))
                    ]

        DeprecateRequirementForm f ->
            if f.itemId /= currentNodeId then
                text ""

            else
                Html.form [ class "rework-form-card", onSubmit SubmitReworkForm ]
                    [ strong [] [ text ("Deprecate Requirement " ++ f.original.id) ]
                    , p [ style "margin" "0", style "font-size" "12.5px", style "color" "var(--fg-muted)" ]
                        [ text "Nothing is deleted from a spec: it stays with its deprecation record so nobody brings it back unnoticed." ]
                    , formInput "Why is this requirement no longer wanted? (required)" f.reason (\v -> UpdateReworkForm (DeprecateRequirementForm { f | reason = v }))
                    , formInput "Replaced by (optional, e.g. #FIL-4)" f.replacedByText (\v -> UpdateReworkForm (DeprecateRequirementForm { f | replacedByText = v }))
                    , formButtons (String.trim f.reason /= "")
                    ]

        AddStoryForm f ->
            if f.itemId /= currentNodeId then
                text ""

            else
                Html.form [ class "rework-form-card", onSubmit SubmitReworkForm ]
                    [ strong [] [ text "Add Story or Experiential Intent" ]
                    , formInput "Unique ID" f.storyId (\v -> UpdateReworkForm (AddStoryForm { f | storyId = v }))
                    , label [ style "display" "flex", style "align-items" "center", style "gap" "6px" ]
                        [ input [ type_ "checkbox", checked f.isDirectIntent, onCheck (\c -> UpdateReworkForm (AddStoryForm { f | isDirectIntent = c })) ] []
                        , text "Direct experiential intent (single sentence instead of 'As …, I want …')"
                        ]
                    , if f.isDirectIntent then
                        formTextarea "Experiential intent (e.g. Combat rewards reading enemy recovery windows rather than trading hits.)" f.directText (\v -> UpdateReworkForm (AddStoryForm { f | directText = v }))

                      else
                        div []
                            [ formInput "As (who)" f.asWho (\v -> UpdateReworkForm (AddStoryForm { f | asWho = v }))
                            , formInput "I want (what)" f.want (\v -> UpdateReworkForm (AddStoryForm { f | want = v }))
                            , formInput "So that (why, optional)" f.soThat (\v -> UpdateReworkForm (AddStoryForm { f | soThat = v }))
                            ]
                    , formInput "Requirements (#IDs separated by commas)" f.requirementsText (\v -> UpdateReworkForm (AddStoryForm { f | requirementsText = v }))
                    , formInput "Related pointers (optional, comma-separated)" f.relatedText (\v -> UpdateReworkForm (AddStoryForm { f | relatedText = v }))
                    , formButtons
                        (String.trim f.storyId
                            /= ""
                            && (if f.isDirectIntent then
                                    String.trim f.directText /= ""

                                else
                                    String.trim f.asWho /= "" && String.trim f.want /= ""
                               )
                        )
                    ]

        ReviseStoryForm f ->
            if f.itemId /= currentNodeId then
                text ""

            else
                Html.form [ class "rework-form-card", onSubmit SubmitReworkForm ]
                    [ strong [] [ text ("Revise Story " ++ f.original.id) ]
                    , label [ style "display" "flex", style "align-items" "center", style "gap" "6px" ]
                        [ input [ type_ "checkbox", checked f.isDirectIntent, onCheck (\c -> UpdateReworkForm (ReviseStoryForm { f | isDirectIntent = c })) ] []
                        , text "Direct experiential intent (single sentence instead of 'As …, I want …')"
                        ]
                    , if f.isDirectIntent then
                        formTextarea "Experiential intent" f.directText (\v -> UpdateReworkForm (ReviseStoryForm { f | directText = v }))

                      else
                        div []
                            [ formInput "As (who)" f.asWho (\v -> UpdateReworkForm (ReviseStoryForm { f | asWho = v }))
                            , formInput "I want (what)" f.want (\v -> UpdateReworkForm (ReviseStoryForm { f | want = v }))
                            , formInput "So that (why, optional)" f.soThat (\v -> UpdateReworkForm (ReviseStoryForm { f | soThat = v }))
                            ]
                    , formInput "Requirements (#IDs separated by commas)" f.requirementsText (\v -> UpdateReworkForm (ReviseStoryForm { f | requirementsText = v }))
                    , formInput "Related pointers (optional, comma-separated)" f.relatedText (\v -> UpdateReworkForm (ReviseStoryForm { f | relatedText = v }))
                    , formButtons
                        (if f.isDirectIntent then
                            String.trim f.directText /= ""

                         else
                            String.trim f.asWho /= "" && String.trim f.want /= ""
                        )
                    ]

        DeprecateStoryForm f ->
            if f.itemId /= currentNodeId then
                text ""

            else
                Html.form [ class "rework-form-card", onSubmit SubmitReworkForm ]
                    [ strong [] [ text ("Deprecate Story " ++ f.original.id) ]
                    , formInput "Why is this story no longer wanted?" f.reason (\v -> UpdateReworkForm (DeprecateStoryForm { f | reason = v }))
                    , formButtons (String.trim f.reason /= "")
                    ]

        AddValueForm f ->
            if f.itemId /= currentNodeId then
                text ""

            else
                Html.form [ class "rework-form-card", onSubmit SubmitReworkForm ]
                    [ strong [] [ text "Add Named Value" ]
                    , div [ style "display" "flex", style "gap" "8px" ]
                        [ div [ style "flex" "1" ]
                            [ formInput "Value ID (e.g. retry.max, color.accent, palette.act-1)" f.valId (\v -> UpdateReworkForm (AddValueForm { f | valId = v })) ]
                        , div [ class "form-row" ]
                            [ span [ class "form-label" ] [ text "Type" ]
                            , select [ class "select", value f.valueType, onInput (\v -> UpdateReworkForm (AddValueForm { f | valueType = v })) ]
                                [ option [ value "text" ] [ text "text" ]
                                , option [ value "number" ] [ text "number" ]
                                , option [ value "color" ] [ text "color" ]
                                , option [ value "palette" ] [ text "palette (comma-separated hex colors)" ]
                                , option [ value "dimension" ] [ text "dimension" ]
                                , option [ value "duration" ] [ text "duration" ]
                                , option [ value "font" ] [ text "font" ]
                                , option [ value "list" ] [ text "list (comma-separated)" ]
                                ]
                            ]
                        ]
                    , formInput
                        (if f.valueType == "palette" then
                            "Hex colors (comma-separated, e.g. #181619, #7a6a63, #e05a2b)"

                         else
                            "Value"
                        )
                        f.valueText
                        (\v -> UpdateReworkForm (AddValueForm { f | valueText = v }))
                    , if f.valueType == "color" then
                        formInput "Dark mode hex (optional, e.g. #4493f8)" f.dark (\v -> UpdateReworkForm (AddValueForm { f | dark = v }))

                      else if f.valueType == "palette" then
                        formInput "Dark mode hexes (optional, same count, comma-separated)" f.dark (\v -> UpdateReworkForm (AddValueForm { f | dark = v }))

                      else if f.valueType == "number" then
                        formInput "Unit (optional, e.g. bpm, bars, bytes)" f.unit (\v -> UpdateReworkForm (AddValueForm { f | unit = v }))

                      else
                        text ""
                    , formInput "Description (optional)" f.description (\v -> UpdateReworkForm (AddValueForm { f | description = v }))
                    , formButtons (String.trim f.valId /= "" && String.trim f.valueText /= "")
                    ]

        ReviseValueForm f ->
            if f.itemId /= currentNodeId then
                text ""

            else
                Html.form [ class "rework-form-card", onSubmit SubmitReworkForm ]
                    [ strong [] [ text ("Revise Value " ++ f.original.id ++ " (" ++ f.original.valueType ++ ")") ]
                    , formInput "Value" f.valueText (\v -> UpdateReworkForm (ReviseValueForm { f | valueText = v }))
                    , if f.original.valueType == "color" || f.original.valueType == "palette" then
                        formInput "Dark mode hex(es) (optional)" f.dark (\v -> UpdateReworkForm (ReviseValueForm { f | dark = v }))

                      else if f.original.valueType == "number" then
                        formInput "Unit (optional)" f.unit (\v -> UpdateReworkForm (ReviseValueForm { f | unit = v }))

                      else
                        text ""
                    , formInput "Description" f.description (\v -> UpdateReworkForm (ReviseValueForm { f | description = v }))
                    , formInput "Why did the value change? (recorded in history when value changes)" f.reason (\v -> UpdateReworkForm (ReviseValueForm { f | reason = v }))
                    , formButtons (String.trim f.valueText /= "")
                    ]

        DeprecateValueForm f ->
            if f.itemId /= currentNodeId then
                text ""

            else
                Html.form [ class "rework-form-card", onSubmit SubmitReworkForm ]
                    [ strong [] [ text ("Deprecate Value " ++ f.original.id) ]
                    , formInput "Why is this named value no longer used?" f.reason (\v -> UpdateReworkForm (DeprecateValueForm { f | reason = v }))
                    , formButtons (String.trim f.reason /= "")
                    ]

        AddFigureForm f ->
            if f.itemId /= currentNodeId then
                text ""

            else
                Html.form [ class "rework-form-card", onSubmit SubmitReworkForm ]
                    [ strong [] [ text "Add Figure / Board Media" ]
                    , div [ style "display" "flex", style "gap" "8px" ]
                        [ div [ style "flex" "1" ]
                            [ formInput "Path inside .spec/ (e.g. assets/shot-1.png or assets/motif.ogg)" f.src (\v -> UpdateReworkForm (AddFigureForm { f | src = v })) ]
                        , div [ style "flex" "1" ]
                            [ formInput "Optional ID (e.g. FIG-shot-1)" f.figId (\v -> UpdateReworkForm (AddFigureForm { f | figId = v })) ]
                        ]
                    , formInput "Caption (optional — framing, cue, or what to take from reference)" f.caption (\v -> UpdateReworkForm (AddFigureForm { f | caption = v }))
                    , formInput "Alt text (optional)" f.alt (\v -> UpdateReworkForm (AddFigureForm { f | alt = v }))
                    , formInput "Depends on (optional, e.g. #FIG-shot-0 for storyboard order)" f.dependsOnText (\v -> UpdateReworkForm (AddFigureForm { f | dependsOnText = v }))
                    , formInput "Related pointers (optional, e.g. #ACT1-2)" f.relatedText (\v -> UpdateReworkForm (AddFigureForm { f | relatedText = v }))
                    , formButtons (String.trim f.src /= "")
                    ]

        ReviseFigureForm f ->
            if f.itemId /= currentNodeId then
                text ""

            else
                Html.form [ class "rework-form-card", onSubmit SubmitReworkForm ]
                    [ strong [] [ text ("Edit Figure " ++ Maybe.withDefault f.originalSrc f.original.id) ]
                    , div [ style "display" "flex", style "gap" "8px" ]
                        [ div [ style "flex" "1" ]
                            [ formInput "Path inside .spec/" f.src (\v -> UpdateReworkForm (ReviseFigureForm { f | src = v })) ]
                        , div [ style "flex" "1" ]
                            [ formInput "Optional ID" f.figId (\v -> UpdateReworkForm (ReviseFigureForm { f | figId = v })) ]
                        ]
                    , formInput "Caption" f.caption (\v -> UpdateReworkForm (ReviseFigureForm { f | caption = v }))
                    , formInput "Alt text" f.alt (\v -> UpdateReworkForm (ReviseFigureForm { f | alt = v }))
                    , formInput "Depends on (comma-separated)" f.dependsOnText (\v -> UpdateReworkForm (ReviseFigureForm { f | dependsOnText = v }))
                    , formInput "Related pointers (comma-separated)" f.relatedText (\v -> UpdateReworkForm (ReviseFigureForm { f | relatedText = v }))
                    , formButtons (String.trim f.src /= "")
                    ]

        DeprecateFigureForm f ->
            if f.itemId /= currentNodeId then
                text ""

            else
                Html.form [ class "rework-form-card", onSubmit SubmitReworkForm ]
                    [ strong [] [ text ("Deprecate Figure " ++ Maybe.withDefault f.originalSrc f.original.id) ]
                    , formInput "Why was this visual or audio reference dropped? (required)" f.reason (\v -> UpdateReworkForm (DeprecateFigureForm { f | reason = v }))
                    , formInput "Replaced by (optional, e.g. #FIG-2)" f.replacedByText (\v -> UpdateReworkForm (DeprecateFigureForm { f | replacedByText = v }))
                    , formButtons (String.trim f.reason /= "")
                    ]


formInput : String -> String -> (String -> Msg) -> Html Msg
formInput lbl val onIn =
    div [ class "form-row" ]
        [ span [ class "form-label" ] [ text lbl ]
        , input [ class "input", value val, onInput onIn ] []
        ]


formTextarea : String -> String -> (String -> Msg) -> Html Msg
formTextarea lbl val onIn =
    div [ class "form-row" ]
        [ span [ class "form-label" ] [ text lbl ]
        , textarea [ class "textarea", value val, onInput onIn ] []
        ]


formButtons : Bool -> Html Msg
formButtons canSave =
    div [ class "form-actions" ]
        [ button [ class "btn btn-sm", type_ "button", onClick CancelReworkForm ] [ text "Cancel" ]
        , button [ class "btn btn-sm btn-primary", type_ "submit", disabled (not canSave) ] [ text "Save to draft" ]
        ]


viewReworkReviewModal : Model -> Html Msg
viewReworkReviewModal model =
    case model.reworkForm of
        ReviewReworkModal state ->
            div [ class "modal-backdrop", onClick CancelReworkForm ]
                [ div
                    [ class "modal-card"
                    , style "width" "min(920px, 94vw)"
                    , style "max-height" "86vh"
                    , Html.Events.stopPropagationOn "click" (Decode.succeed ( UpdateReworkReviewNote state.note, True ))
                    ]
                    [ div [ class "modal-header", style "justify-content" "space-between" ]
                        [ strong [ style "font-size" "15px" ] [ text "Review Spec Rework — Hand Over or Apply to .spec/" ]
                        , button [ class "btn btn-sm", onClick CancelReworkForm ] [ text "Close" ]
                        ]
                    , div [ class "modal-body", style "padding" "16px 20px" ]
                        (case state.review of
                            Nothing ->
                                [ div [ style "padding" "24px", style "text-align" "center" ] [ text "Building semantic diff & agent handover…" ] ]

                            Just rev ->
                                let
                                    hasRunningAgent =
                                        List.any (\s -> s.kind == "agent" && s.running) model.ptySessions
                                in
                                [ div [ style "display" "flex", style "gap" "10px", style "align-items" "center", style "justify-content" "space-between", style "margin-bottom" "14px", style "flex-wrap" "wrap" ]
                                    [ div []
                                        [ strong [] [ text "Changed files: " ]
                                        , span [ class "mono" ] [ text (String.join ", " rev.changedFiles) ]
                                        ]
                                    , div [ style "display" "flex", style "gap" "8px", style "flex-wrap" "wrap" ]
                                        [ if hasRunningAgent then
                                            button
                                                [ class "btn"
                                                , onClick (SendPromptToActiveAgent rev.handoverPrompt)
                                                ]
                                                [ text "Send to active Agent" ]

                                          else
                                            text ""
                                        , button
                                            [ class "btn"
                                            , onClick (PrepareNewAgentWithPrompt "Spec rework" rev.handoverPrompt)
                                            ]
                                            [ text
                                                (if hasRunningAgent then
                                                    "New Agent session…"

                                                 else
                                                    "Hand over to Agent session…"
                                                )
                                            ]
                                        , button
                                            [ class "btn btn-primary"
                                            , onClick ApplyReworkToDisk
                                            ]
                                            [ text "Apply to .spec/ on disk" ]
                                        ]
                                    ]
                                , div [ class "form-row", style "margin-bottom" "14px" ]
                                    [ span [ class "form-label" ] [ text "Optional note for the coding agent (included in handover prompt)" ]
                                    , div [ style "display" "flex", style "gap" "8px" ]
                                        [ input
                                            [ class "input"
                                            , style "flex" "1"
                                            , placeholder "Any extra implementation instructions for the agent…"
                                            , value state.note
                                            , onInput UpdateReworkReviewNote
                                            ]
                                            []
                                        , button [ class "btn btn-sm", onClick RefreshReworkReview ] [ text "Update prompt" ]
                                        ]
                                    ]
                                , if List.isEmpty rev.reconcile then
                                    text ""

                                  else
                                    div [ class "entry-card", style "margin-bottom" "14px" ]
                                        [ strong []
                                            [ text ("Related entries not changed here (agent will reconcile " ++ String.fromInt (List.length rev.reconcile) ++ "):") ]
                                        , ul [ style "margin" "6px 0 0", style "padding-left" "18px", style "font-size" "12.5px" ]
                                            (List.map
                                                (\r ->
                                                    li []
                                                        [ span [ class "mono", style "font-weight" "700" ] [ text r.label ]
                                                        , text (": \"" ++ r.text ++ "\" (touches " ++ String.join ", " r.because ++ ")")
                                                        ]
                                                )
                                                rev.reconcile
                                            )
                                        ]
                                , SpecDiffView.viewSpecDiff
                                    { diff = rev.diff
                                    , activeFilter = model.specCompareFilter
                                    , onFilter = SetSpecCompareFilter
                                    , expandedUnchanged = model.expandedUnchangedReqs
                                    , onToggleUnchanged = ToggleUnchangedReqs
                                    , onOpenInSpec = SelectSpecNode
                                    }
                                ]
                        )
                    ]
                ]

        _ ->
            text ""


viewSpecLightboxModal : Model -> Html Msg
viewSpecLightboxModal model =
    case ( model.specLightbox, model.loadedSpec ) of
        ( Just lb, Just spec ) ->
            let
                fig =
                    lb.figure

                total =
                    List.length lb.gallery

                curPos =
                    lb.gallery
                        |> List.indexedMap Tuple.pair
                        |> List.filter (\( _, g ) -> g.src == fig.src && g.id == fig.id)
                        |> List.head
                        |> Maybe.map (\( idx, _ ) -> idx + 1)
                        |> Maybe.withDefault 1

                relKeys =
                    case fig.id of
                        Just fid ->
                            Dict.get ("#" ++ fid) spec.relations |> Maybe.withDefault fig.related

                        Nothing ->
                            fig.related

                stopClick msg =
                    Html.Events.stopPropagationOn "click" (Decode.succeed ( msg, True ))

                stepZoomDown =
                    if lb.zoom == 0 then
                        75

                    else if lb.zoom <= 50 then
                        50

                    else
                        lb.zoom - 25

                stepZoomUp =
                    if lb.zoom == 0 then
                        150

                    else
                        Basics.min 400 (lb.zoom + 50)
            in
            case Dict.get fig.src spec.assets of
                Nothing ->
                    text ""

                Just dataUrl ->
                    div [ class "spec-lightbox-backdrop", onClick CloseSpecLightbox ]
                        [ div [ class "spec-lightbox-topbar", stopClick (SetSpecLightboxZoom lb.zoom) ]
                            [ div [ style "display" "flex", style "align-items" "center", style "gap" "8px", style "flex-wrap" "wrap" ]
                                [ case fig.id of
                                    Just fid ->
                                        span [ class "entry-id", style "font-size" "13px" ] [ text fid ]

                                    Nothing ->
                                        text ""
                                , span [ class "mono", style "font-size" "12px", style "opacity" "0.8" ] [ text (".spec/" ++ fig.src) ]
                                , if total > 1 then
                                    span [ class "badge" ]
                                        [ text (String.fromInt curPos ++ " / " ++ String.fromInt total ++ " (← / →)") ]

                                  else
                                    text ""
                                ]
                            , div [ style "display" "flex", style "align-items" "center", style "gap" "6px", style "flex-wrap" "wrap" ]
                                [ button
                                    [ class
                                        ("btn btn-sm"
                                            ++ (if lb.zoom == 0 then
                                                    " btn-active"

                                                else
                                                    ""
                                               )
                                        )
                                    , onClick (SetSpecLightboxZoom 0)
                                    ]
                                    [ text "Fit" ]
                                , button
                                    [ class
                                        ("btn btn-sm"
                                            ++ (if lb.zoom == 100 then
                                                    " btn-active"

                                                else
                                                    ""
                                               )
                                        )
                                    , onClick (SetSpecLightboxZoom 100)
                                    ]
                                    [ text "100%" ]
                                , button [ class "btn btn-sm", onClick (SetSpecLightboxZoom stepZoomDown), title "Zoom out" ] [ text "−" ]
                                , if lb.zoom > 0 then
                                    span [ class "mono", style "font-size" "11.5px", style "min-width" "40px", style "text-align" "center" ]
                                        [ text (String.fromInt lb.zoom ++ "%") ]

                                  else
                                    text ""
                                , button [ class "btn btn-sm", onClick (SetSpecLightboxZoom stepZoomUp), title "Zoom in" ] [ text "+" ]
                                , if spec.source == "working" then
                                    button [ class "btn btn-sm", onClick (OpenFile (".spec/" ++ fig.src) 1) ]
                                        [ text "Open file" ]

                                  else
                                    text ""
                                , button [ class "btn btn-sm btn-primary", onClick CloseSpecLightbox ]
                                    [ text "Close (Esc)" ]
                                ]
                            ]
                        , div [ class "spec-lightbox-stage" ]
                            [ if total > 1 then
                                button
                                    [ class "spec-lightbox-nav prev"
                                    , stopClick (StepSpecLightbox -1)
                                    , title "Previous image (←)"
                                    ]
                                    [ text "‹" ]

                              else
                                text ""
                            , if lb.zoom == 0 then
                                img
                                    [ src dataUrl
                                    , alt (Maybe.withDefault fig.src fig.alt)
                                    , class "spec-lightbox-img-fit"
                                    , stopClick (SetSpecLightboxZoom 150)
                                    , title "Click to zoom in"
                                    ]
                                    []

                              else
                                img
                                    [ src dataUrl
                                    , alt (Maybe.withDefault fig.src fig.alt)
                                    , class "spec-lightbox-img-zoomed"
                                    , style "width" (String.fromInt lb.zoom ++ "%")
                                    , stopClick (SetSpecLightboxZoom 0)
                                    , title "Click to fit to screen"
                                    ]
                                    []
                            , if total > 1 then
                                button
                                    [ class "spec-lightbox-nav next"
                                    , stopClick (StepSpecLightbox 1)
                                    , title "Next image (→)"
                                    ]
                                    [ text "›" ]

                              else
                                text ""
                            ]
                        , div [ class "spec-lightbox-footer", stopClick (SetSpecLightboxZoom lb.zoom) ]
                            [ div [ style "flex" "1", style "min-width" "200px" ]
                                [ text
                                    (case fig.caption of
                                        Just cap ->
                                            cap

                                        Nothing ->
                                            Maybe.withDefault (".spec/" ++ fig.src) fig.alt
                                    )
                                ]
                            , div [ style "display" "flex", style "gap" "6px", style "flex-wrap" "wrap", style "align-items" "center" ]
                                ((if List.isEmpty fig.dependsOn then
                                    []

                                  else
                                    span [ style "font-size" "11.5px", style "opacity" "0.75" ] [ text "After:" ]
                                        :: List.map (viewRefChip spec) fig.dependsOn
                                 )
                                    ++ (if List.isEmpty relKeys then
                                            []

                                        else
                                            span [ style "font-size" "11.5px", style "opacity" "0.75", style "margin-left" "6px" ] [ text "Touches:" ]
                                                :: List.map (viewRefChip spec) relKeys
                                       )
                                )
                            ]
                        ]

        _ ->
            text ""



-- SEARCH & ID SUGGESTIONS
-- Spec: charter.SPC-6, charter.SPC-10, charter.RWK-2, charter.RWK-3, charter.RWK-6


findSpecEntries : LoadedSpec -> String -> SpecFindTab -> List SearchEntry
findSpecEntries spec rawQuery tab =
    let
        words =
            rawQuery
                |> String.toLower
                |> String.words
                |> List.filter (\w -> w /= "")

        whole =
            String.join " " words

        allEntries =
            buildIndexEntries spec

        hasAll hay =
            let
                low =
                    String.toLower hay
            in
            List.all (\w -> String.contains w low) words

        keepTab entry =
            case tab of
                FindAll ->
                    not (List.isEmpty words)

                FindRequirements ->
                    entry.kind == "requirement" && not entry.deprecated

                FindStories ->
                    entry.kind == "story" && not entry.deprecated

                FindValues ->
                    entry.kind == "value" && not entry.deprecated

                FindFigures ->
                    entry.kind == "figure" && not entry.deprecated

                FindDeprecated ->
                    entry.deprecated

        rankEntry entry =
            if List.isEmpty words then
                Just ( 0, entry )

            else
                let
                    lowId =
                        String.toLower entry.id

                    lowTitle =
                        if entry.kind == "part" then
                            String.toLower entry.nodeTitle

                        else
                            ""
                in
                if lowId == whole || (lowTitle /= "" && lowTitle == whole) then
                    Just ( 0, entry )

                else if String.startsWith whole lowId then
                    Just ( 1, entry )

                else if String.contains whole lowId || (lowTitle /= "" && hasAll lowTitle) then
                    Just ( 2, entry )

                else if hasAll entry.text then
                    Just ( 3, entry )

                else if hasAll (entry.id ++ "\n" ++ entry.text ++ "\n" ++ entry.more) then
                    Just ( 4, entry )

                else
                    Nothing
    in
    allEntries
        |> List.filter keepTab
        |> List.filterMap rankEntry
        |> List.sortBy (\( r, e ) -> ( r, e.id ))
        |> List.map Tuple.second


buildIndexEntries : LoadedSpec -> List SearchEntry
buildIndexEntries spec =
    spec.nodes
        |> Dict.values
        |> List.concatMap
            (\node ->
                let
                    itemDep =
                        node.item |> Maybe.andThen .deprecation |> (/=) Nothing

                    partEntries =
                        if node.id == "" then
                            []

                        else
                            [ { kind = "part"
                              , id = node.id
                              , nodeId = node.id
                              , nodeTitle = node.title
                              , text = node.item |> Maybe.andThen .summary |> Maybe.withDefault node.title
                              , more =
                                    String.join "\n"
                                        [ node.title
                                        , node.item |> Maybe.andThen .description |> Maybe.withDefault ""
                                        , node.item |> Maybe.andThen .deprecation |> Maybe.map .reason |> Maybe.withDefault ""
                                        ]
                              , deprecated = itemDep
                              }
                            ]

                    storyEntries =
                        node.item
                            |> Maybe.map .stories
                            |> Maybe.withDefault []
                            |> List.map
                                (\s ->
                                    { kind = "story"
                                    , id = s.id
                                    , nodeId = node.id
                                    , nodeTitle = node.title
                                    , text = formatStorySentence s
                                    , more = s.deprecation |> Maybe.map .reason |> Maybe.withDefault ""
                                    , deprecated = itemDep || s.deprecation /= Nothing
                                    }
                                )

                    reqEntries =
                        node.item
                            |> Maybe.map .requirements
                            |> Maybe.withDefault []
                            |> List.map
                                (\r ->
                                    { kind = "requirement"
                                    , id = r.id
                                    , nodeId = node.id
                                    , nodeTitle = node.title
                                    , text = r.text
                                    , more =
                                        String.join "\n"
                                            ((r.deprecation |> Maybe.map .reason |> Maybe.withDefault "")
                                                :: List.concatMap (\h -> [ h.text, h.reason ]) r.history
                                            )
                                    , deprecated = itemDep || r.deprecation /= Nothing
                                    }
                                )

                    valEntries =
                        node.item
                            |> Maybe.map .values
                            |> Maybe.withDefault []
                            |> List.map
                                (\v ->
                                    { kind = "value"
                                    , id = v.id
                                    , nodeId = node.id
                                    , nodeTitle = node.title
                                    , text = v.displayValue ++ (v.description |> Maybe.map (\d -> ": " ++ d) |> Maybe.withDefault "")
                                    , more =
                                        String.join "\n"
                                            ((v.deprecation |> Maybe.map .reason |> Maybe.withDefault "")
                                                :: List.map .reason v.history
                                            )
                                    , deprecated = itemDep || v.deprecation /= Nothing
                                    }
                                )
                    figEntries =
                        node.item
                            |> Maybe.map .figures
                            |> Maybe.withDefault []
                            |> List.map
                                (\f ->
                                    { kind = "figure"
                                    , id = Maybe.withDefault f.src f.id
                                    , nodeId = node.id
                                    , nodeTitle = node.title
                                    , text = f.caption |> Maybe.withDefault f.src
                                    , more =
                                        String.join "\n"
                                            [ f.src
                                            , Maybe.withDefault "" f.alt
                                            , f.deprecation |> Maybe.map .reason |> Maybe.withDefault ""
                                            ]
                                    , deprecated = itemDep || f.deprecation /= Nothing
                                    }
                                )
                in
                partEntries ++ storyEntries ++ reqEntries ++ valEntries ++ figEntries
            )


suggestRequirementId : LoadedSpec -> String -> String
suggestRequirementId spec itemId =
    let
        takenSet =
            collectAllIds spec

        ownReqs =
            Dict.get itemId spec.nodes
                |> Maybe.andThen .item
                |> Maybe.map .requirements
                |> Maybe.withDefault []

        prefix =
            case List.head ownReqs of
                Just firstReq ->
                    case String.split "-" firstReq.id of
                        p :: _ :: _ ->
                            p ++ "-"

                        _ ->
                            defaultPrefix itemId

                Nothing ->
                    defaultPrefix itemId

        findFree n =
            let
                cand =
                    prefix ++ String.fromInt n
            in
            if Set.member cand takenSet then
                findFree (n + 1)

            else
                cand
    in
    findFree (List.length ownReqs + 1)


defaultPrefix : String -> String
defaultPrefix itemId =
    let
        base =
            itemId
                |> String.split "/"
                |> List.reverse
                |> List.head
                |> Maybe.withDefault "APP"
                |> String.toUpper
                |> String.filter Char.isAlphaNum
                |> String.left 3
    in
    (if base == "" then
        "REQ"

     else
        base
    )
        ++ "-"


suggestStoryId : LoadedSpec -> String
suggestStoryId spec =
    let
        taken =
            collectAllIds spec

        findFree n =
            let
                cand =
                    "US-" ++ String.fromInt n
            in
            if Set.member cand taken then
                findFree (n + 1)

            else
                cand
    in
    findFree (spec.counts.stories + 1)


collectAllIds : LoadedSpec -> Set String
collectAllIds spec =
    spec.nodes
        |> Dict.values
        |> List.concatMap
            (\n ->
                case n.item of
                    Nothing ->
                        []

                    Just it ->
                        List.map .id it.requirements
                            ++ List.map .id it.stories
                            ++ List.map .id it.values
                            ++ List.filterMap .id it.figures
            )
        |> Set.fromList
