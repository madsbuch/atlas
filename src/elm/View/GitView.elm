module View.GitView exposing (viewGitSurface)

-- Live Git update visualization: branch & comparison bar, folder/file change
-- volume bars, recent commit timeline, unified & side-by-side word-level diffs,
-- and semantic `.spec` diff cards.
-- Spec: APP-5, GIT-1, GIT-2, GIT-3, GIT-4, GIT-5, GIT-6, GIT-7, GIT-8

import Array
import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Events exposing (onClick, onInput)
import Set
import Types exposing (..)
import View.SpecDiffView as SpecDiffView


viewGitSurface : Model -> Html Msg
viewGitSurface model =
    case model.gitOverview of
        Nothing ->
            div [ class "empty-state" ]
                [ h3 [] [ text "Loading Git status…" ] ]

        Just git ->
            if not git.isRepo then
                div [ class "empty-state" ]
                    [ h3 [] [ text "Not a Git repository" ]
                    , p [] [ text "Initialize Git in this workspace (`git init`) to visualize live changes and branch comparisons." ]
                    ]

            else
                div [ style "display" "flex", style "flex-direction" "column", style "width" "100%", style "height" "100%" ]
                    [ viewGitSummaryBar model git
                    , div [ class "split-pane", style "flex" "1" ]
                        [ viewGitSidebar model git
                        , node "atlas-pane-resizer" [ attribute "axis" "x" ] []
                        , viewGitDetailPane model git
                        ]
                    ]


viewGitSummaryBar : Model -> GitOverview -> Html Msg
viewGitSummaryBar model git =
    div [ class "git-summary-strip" ]
        [ div [ style "display" "flex", style "align-items" "center", style "gap" "8px", style "flex-wrap" "wrap" ]
            [ span [ class "git-branch-pill" ]
                [ text
                    ("⎇ "
                        ++ (if git.branch == "" then
                                "unborn"

                            else
                                git.branch
                           )
                        ++ (if git.headShort == "" then
                                ""

                            else
                                " @ " ++ git.headShort
                           )
                    )
                ]
            , case git.upstream of
                Just up ->
                    span [ class "badge" ]
                        [ text
                            (up
                                ++ " ↑"
                                ++ String.fromInt git.ahead
                                ++ " ↓"
                                ++ String.fromInt git.behind
                            )
                        ]

                Nothing ->
                    text ""
            , span [ class "badge badge-accent" ] [ text git.compareLabel ]
            , span [ class "mono", style "font-weight" "700" ]
                [ text (String.fromInt (List.length git.files) ++ " changed") ]
            , span [ class "mono", style "color" "var(--success)", style "font-weight" "700" ]
                [ text ("+" ++ String.fromInt git.totalAdditions) ]
            , span [ class "mono", style "color" "var(--danger)", style "font-weight" "700" ]
                [ text ("-" ++ String.fromInt git.totalDeletions) ]
            ]
        , div [ style "display" "flex", style "align-items" "center", style "gap" "6px", style "flex-wrap" "wrap" ]
            [ modeButton model.gitMode "working" "" "All vs HEAD"
            , modeButton model.gitMode "unstaged" "" "Unstaged"
            , modeButton model.gitMode "staged" "" "Staged"
            , select
                [ class "select"
                , onInput SelectGitBranchTarget
                , value
                    (if model.gitMode == "branch" then
                        model.gitTarget

                     else
                        ""
                    )
                ]
                (option [ value "" ] [ text "Compare vs branch…" ]
                    :: List.map
                        (\b -> option [ value b ] [ text ("vs " ++ b) ])
                        git.branches
                )
            , button
                [ class
                    ("btn btn-sm"
                        ++ (if model.diffLayout == UnifiedDiff then
                                " btn-active"

                            else
                                ""
                           )
                    )
                , onClick (SetDiffLayout UnifiedDiff)
                ]
                [ text "Unified" ]
            , button
                [ class
                    ("btn btn-sm"
                        ++ (if model.diffLayout == SplitDiff then
                                " btn-active"

                            else
                                ""
                           )
                    )
                , onClick (SetDiffLayout SplitDiff)
                ]
                [ text "Side-by-side" ]
            ]
        ]


modeButton : String -> String -> String -> String -> Html Msg
modeButton current mode target labelText =
    button
        [ class
            ("btn btn-sm"
                ++ (if current == mode then
                        " btn-active"

                    else
                        ""
                   )
            )
        , onClick (SetGitMode mode target)
        ]
        [ text labelText ]


viewGitSidebar : Model -> GitOverview -> Html Msg
viewGitSidebar model git =
    let
        maxLines =
            git.files
                |> List.map (\f -> f.additions + f.deletions)
                |> List.maximum
                |> Maybe.withDefault 1
                |> Basics.max 1

        filesByFolder folder =
            List.filter (\f -> f.folder == folder) git.files
    in
    aside [ class "side-column wide" ]
        [ case git.specDiff of
            Just sd ->
                div [ style "padding" "8px 10px", style "border-bottom" "1px solid var(--border)" ]
                    [ button
                        [ class
                            ("btn"
                                ++ (if model.gitShowSpecOverview then
                                        " btn-active"

                                    else
                                        ""
                                   )
                            )
                        , style "width" "100%"
                        , style "justify-content" "space-between"
                        , onClick SelectGitSpecOverview
                        ]
                        [ span [ style "font-weight" "700" ]
                            [ text ("Spec updated (" ++ String.fromInt (List.length sd.items) ++ " parts)") ]
                        , if sd.counts.weakened > 0 then
                            span [ class "badge badge-danger" ]
                                [ text (String.fromInt sd.counts.weakened ++ " weakened") ]

                          else
                            span [ class "badge badge-success" ] [ text "Semantic diff" ]
                        ]
                    ]

            Nothing ->
                text ""
        , div [ class "side-scroll" ]
            (if List.isEmpty git.files then
                [ div [ style "padding" "24px 12px", style "text-align" "center", style "color" "var(--fg-muted)" ]
                    [ strong [ style "display" "block", style "color" "var(--fg)", style "margin-bottom" "4px" ]
                        [ text "Working tree is clean" ]
                    , text "As soon as an agent modifies or creates files, live updates appear here automatically."
                    ]
                ]

             else
                List.map
                    (\folderSummary ->
                        div [ class "folder-heat-card" ]
                            [ div [ class "folder-heat-header" ]
                                [ span [ class "mono" ] [ text folderSummary.folder ]
                                , span [ class "mono" ]
                                    [ span [ style "color" "var(--success)" ] [ text ("+" ++ String.fromInt folderSummary.additions) ]
                                    , text " "
                                    , span [ style "color" "var(--danger)" ] [ text ("-" ++ String.fromInt folderSummary.deletions) ]
                                    ]
                                ]
                            , div []
                                (List.map (viewChangedFileRow model.selectedGitFile model.gitShowSpecOverview maxLines)
                                    (filesByFolder folderSummary.folder)
                                )
                            ]
                    )
                    git.folders
            )
        , div [ class "commit-list" ]
            (div [ class "side-title", style "padding" "2px 6px 6px" ]
                [ text ("Recent commits (" ++ String.fromInt (List.length git.recentCommits) ++ ")") ]
                :: (if List.isEmpty git.recentCommits then
                        [ div [ style "padding" "6px", style "color" "var(--fg-muted)", style "font-size" "12px" ]
                            [ text "No commits on HEAD yet." ]
                        ]

                    else
                        List.map (viewCommitRow model.gitMode model.gitTarget) git.recentCommits
                   )
            )
        ]


viewChangedFileRow : Maybe String -> Bool -> Int -> ChangedFileSummary -> Html Msg
viewChangedFileRow selectedPath specOverviewActive maxLines file =
    let
        shortName =
            file.path
                |> String.split "/"
                |> List.reverse
                |> List.head
                |> Maybe.withDefault file.path

        addPct =
            String.fromInt ((file.additions * 100) // maxLines) ++ "%"

        delPct =
            String.fromInt ((file.deletions * 100) // maxLines) ++ "%"

        isSelected =
            not specOverviewActive && selectedPath == Just file.path
    in
    button
        [ class
            ("git-file-row"
                ++ (if isSelected then
                        " selected"

                    else
                        ""
                   )
            )
        , onClick (SelectGitFile file.path)
        ]
        [ div [ class "git-file-top" ]
            [ statusChip file.status
            , span [ class "git-file-name", title file.path ] [ text shortName ]
            , if file.isSpec then
                span [ class "badge badge-accent" ] [ text ".spec" ]

              else
                text ""
            ]
        , div [ class "git-file-top" ]
            [ span [ style "font-size" "11px", style "color" "var(--fg-muted)" ]
                [ text
                    (case ( file.staged, file.unstaged ) of
                        ( True, True ) ->
                            "staged + unstaged"

                        ( True, False ) ->
                            "staged"

                        _ ->
                            file.status
                    )
                ]
            , div [ class "change-meter" ]
                [ span [ style "color" "var(--success)" ] [ text ("+" ++ String.fromInt file.additions) ]
                , span [ style "color" "var(--danger)" ] [ text ("-" ++ String.fromInt file.deletions) ]
                , div [ class "meter-track" ]
                    [ div [ class "meter-add", style "width" addPct ] []
                    , div [ class "meter-del", style "width" delPct ] []
                    ]
                ]
            ]
        ]


statusChip : String -> Html msg
statusChip st =
    let
        ( code, cls ) =
            case st of
                "added" ->
                    ( "A", "status-added" )

                "untracked" ->
                    ( "U", "status-untracked" )

                "deleted" ->
                    ( "D", "status-deleted" )

                "renamed" ->
                    ( "R", "status-renamed" )

                "conflicted" ->
                    ( "!", "status-conflicted" )

                _ ->
                    ( "M", "status-modified" )
    in
    span [ class ("status-letter " ++ cls) ] [ text code ]


viewCommitRow : String -> String -> CommitSummary -> Html Msg
viewCommitRow mode target commit =
    let
        active =
            mode == "commit" && target == commit.hash
    in
    button
        [ class
            ("commit-row"
                ++ (if active then
                        " selected"

                    else
                        ""
                   )
            )
        , onClick (SelectGitCommit commit.hash)
        , title (commit.author ++ " · " ++ commit.relativeTime)
        ]
        [ span [ class "mono", style "color" "var(--accent)", style "font-weight" "600" ]
            [ text commit.shortHash ]
        , span [ class "commit-subject" ] [ text commit.subject ]
        , span [ style "font-size" "11px", style "color" "var(--fg-subtle)" ]
            [ text commit.relativeTime ]
        ]


viewGitDetailPane : Model -> GitOverview -> Html Msg
viewGitDetailPane model git =
    div [ class "main-column" ]
        (if model.gitShowSpecOverview then
            case git.specDiff of
                Just sd ->
                    [ div [ class "main-header" ]
                        [ strong [] [ text "Semantic Spec Changes in Git" ]
                        , span [ style "color" "var(--fg-muted)", style "font-size" "12px" ]
                            [ text "Items, stories, requirements and values compared by meaning" ]
                        ]
                    , div [ class "main-scroll padded" ]
                        [ div [ class "spec-container" ]
                            [ SpecDiffView.viewSpecDiff
                                { diff = sd
                                , activeFilter = model.gitSpecFilter
                                , onFilter = SetGitSpecFilter
                                , expandedUnchanged = model.expandedUnchangedReqs
                                , onToggleUnchanged = ToggleUnchangedReqs
                                , onOpenInSpec = JumpFromGitToSpec
                                }
                            ]
                        ]
                    ]

                Nothing ->
                    [ div [ class "empty-state" ] [ h3 [] [ text "No .spec changes in this comparison" ] ] ]

         else
            case model.selectedGitDiff of
                Nothing ->
                    [ div [ class "empty-state" ]
                        [ h3 [] [ text "Select a changed file to inspect its diff" ]
                        , p [] [ text "Pick any changed file from the visual folder map on the left, or click a recent commit below it." ]
                        ]
                    ]

                Just fd ->
                    [ div [ class "main-header" ]
                        [ div [ style "display" "flex", style "align-items" "center", style "gap" "8px", style "flex-wrap" "wrap" ]
                            [ statusChip fd.status
                            , span [ class "mono", style "font-weight" "700" ] [ text fd.path ]
                            , case fd.oldPath of
                                Just old ->
                                    span [ class "badge badge-done" ] [ text ("from " ++ old) ]

                                Nothing ->
                                    text ""
                            , span [ class "mono", style "color" "var(--success)" ] [ text ("+" ++ String.fromInt fd.additions) ]
                            , span [ class "mono", style "color" "var(--danger)" ] [ text ("-" ++ String.fromInt fd.deletions) ]
                            ]
                        , div [ style "display" "flex", style "gap" "6px", style "align-items" "center" ]
                            [ if fd.specItemChange /= Nothing then
                                button
                                    [ class
                                        ("btn btn-sm"
                                            ++ (if not model.gitRawSpecJson then
                                                    " btn-active"

                                                else
                                                    ""
                                               )
                                        )
                                    , onClick ToggleGitRawSpecJson
                                    ]
                                    [ text
                                        (if model.gitRawSpecJson then
                                            "Show Semantic Spec Diff"

                                         else
                                            "Show Raw JSON Diff"
                                        )
                                    ]

                              else
                                text ""
                            , if fd.isSpec then
                                button
                                    [ class "btn btn-sm"
                                    , onClick (JumpFromGitToSpec (specIdFromPath fd.path) Nothing)
                                    ]
                                    [ text "Open in Spec" ]

                              else
                                text ""
                            , if fd.status /= "deleted" then
                                button
                                    [ class "btn btn-sm btn-primary"
                                    , onClick (JumpFromGitToEditor fd.path 1)
                                    ]
                                    [ text "Open in Editor" ]

                              else
                                text ""
                            ]
                        ]
                    , div [ class "main-scroll" ]
                        [ case ( fd.specItemChange, model.gitRawSpecJson ) of
                            ( Just itemChange, False ) ->
                                div [ style "padding" "20px 24px" ]
                                    [ div [ class "spec-container" ]
                                        [ SpecDiffView.viewItemChangeCard
                                            { item = itemChange
                                            , showUnchanged = Set.member itemChange.id model.expandedUnchangedReqs
                                            , onToggleUnchanged = ToggleUnchangedReqs
                                            , onOpenInSpec = JumpFromGitToSpec
                                            }
                                        ]
                                    ]

                            _ ->
                                if fd.isBinary then
                                    div [ class "empty-state" ]
                                        [ h3 [] [ text "Binary file changed" ]
                                        , p [ class "mono" ] [ text fd.path ]
                                        ]

                                else if List.isEmpty fd.hunks then
                                    div [ class "empty-state" ]
                                        [ h3 [] [ text "No textual line changes" ]
                                        , p [] [ text "File mode or empty file change." ]
                                        ]

                                else
                                    div [ class "diff-card" ]
                                        (List.concatMap (viewHunk model.diffLayout fd.path) fd.hunks)
                        ]
                    ]
        )


viewHunk : DiffLayout -> String -> Hunk -> List (Html Msg)
viewHunk layout filePath hunk =
    [ div [ class "hunk-header" ]
        [ span [] [ text hunk.header ]
        , button
            [ class "link-btn"
            , onClick (JumpFromGitToEditor filePath (Basics.max 1 hunk.newStart))
            ]
            [ text ("Edit @ L" ++ String.fromInt (Basics.max 1 hunk.newStart)) ]
        ]
    , case layout of
        UnifiedDiff ->
            table [ class "diff-table" ]
                [ tbody [] (List.map (viewUnifiedLine filePath) hunk.lines) ]

        SplitDiff ->
            let
                arr =
                    Array.fromList hunk.lines
            in
            table [ class "diff-table" ]
                [ tbody []
                    (List.map
                        (\sr ->
                            viewSplitRow filePath
                                (sr.left |> Maybe.andThen (\i -> Array.get i arr))
                                (sr.right |> Maybe.andThen (\i -> Array.get i arr))
                        )
                        hunk.splitRows
                    )
                ]
    ]


viewUnifiedLine : String -> DiffLine -> Html Msg
viewUnifiedLine filePath line =
    let
        rowCls =
            case line.kind of
                "add" ->
                    "diff-row-add"

                "del" ->
                    "diff-row-del"

                _ ->
                    ""

        prefix =
            case line.kind of
                "add" ->
                    "+"

                "del" ->
                    "-"

                "meta" ->
                    "\\"

                _ ->
                    " "

        jumpLine =
            line.newNo |> Maybe.withDefault (Maybe.withDefault 1 line.oldNo)
    in
    tr [ class rowCls ]
        [ td [ class "diff-num", onClick (JumpFromGitToEditor filePath jumpLine) ]
            [ text (line.oldNo |> Maybe.map String.fromInt |> Maybe.withDefault "") ]
        , td [ class "diff-num", onClick (JumpFromGitToEditor filePath jumpLine) ]
            [ text (line.newNo |> Maybe.map String.fromInt |> Maybe.withDefault "") ]
        , td [ class "diff-code" ]
            (span [ style "color" "var(--fg-subtle)", style "user-select" "none", style "margin-right" "6px" ] [ text prefix ]
                :: renderLineSegments line.kind line.text line.segments
            )
        ]


viewSplitRow : String -> Maybe DiffLine -> Maybe DiffLine -> Html Msg
viewSplitRow filePath leftOpt rightOpt =
    tr []
        (renderSplitSide filePath leftOpt ++ renderSplitSide filePath rightOpt)


renderSplitSide : String -> Maybe DiffLine -> List (Html Msg)
renderSplitSide filePath sideOpt =
    case sideOpt of
        Nothing ->
            [ td [ class "diff-num split-cell-empty" ] []
            , td [ class "diff-code split-cell-empty" ] []
            ]

        Just line ->
            let
                ( numCls, codeCls, lineNum ) =
                    case line.kind of
                        "add" ->
                            ( "diff-num", "diff-code", line.newNo )

                        "del" ->
                            ( "diff-num", "diff-code", line.oldNo )

                        _ ->
                            ( "diff-num", "diff-code", line.newNo |> Maybe.map Just |> Maybe.withDefault line.oldNo )

                numBg =
                    case line.kind of
                        "add" ->
                            "var(--diff-add-num)"

                        "del" ->
                            "var(--diff-del-num)"

                        _ ->
                            "transparent"

                codeBg =
                    case line.kind of
                        "add" ->
                            "var(--diff-add-bg)"

                        "del" ->
                            "var(--diff-del-bg)"

                        _ ->
                            "transparent"

                targetLine =
                    lineNum |> Maybe.withDefault 1
            in
            [ td
                [ class numCls
                , style "background" numBg
                , onClick (JumpFromGitToEditor filePath targetLine)
                ]
                [ text (lineNum |> Maybe.map String.fromInt |> Maybe.withDefault "") ]
            , td [ class codeCls, style "background" codeBg ]
                (renderLineSegments line.kind line.text line.segments)
            ]


renderLineSegments : String -> String -> List WordSegment -> List (Html msg)
renderLineSegments kind fallback segs =
    if List.isEmpty segs then
        [ text fallback ]

    else
        let
            wordCls =
                if kind == "add" then
                    "word-add"

                else
                    "word-del"
        in
        List.map
            (\seg ->
                if seg.changed then
                    span [ class wordCls ] [ text seg.text ]

                else
                    span [] [ text seg.text ]
            )
            segs


specIdFromPath : String -> String
specIdFromPath path =
    let
        rel =
            if String.startsWith ".spec/" path then
                String.dropLeft 6 path

            else
                path

        noExt =
            if String.endsWith ".json" rel then
                String.dropRight 5 rel

            else
                rel
    in
    if noExt == "index" then
        ""

    else if String.endsWith "/index" noExt then
        String.dropRight 6 noExt

    else
        noExt
