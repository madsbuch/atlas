module View.AgentsView exposing (viewAgentsSurface)

-- Dedicated CLI Agent Sessions surface (`Ctrl+4` / `Cmd+4`): full-surface
-- new-session launcher, active PTY session roster, optional `git worktree`
-- branch isolation, and interactive xterm terminals for external CLI coding
-- agents (`agy`, `pi`, `claude`, `opencode`, `codex`, or custom commands).
-- Spec: APP-5, AGT-1, AGT-2, AGT-3, AGT-4, AGT-5, AGT-6

import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Events exposing (onCheck, onClick, onInput, onSubmit)
import Json.Encode as Encode
import Types exposing (..)


viewAgentsSurface : Model -> Html Msg
viewAgentsSurface model =
    let
        agentSessions =
            List.filter (\s -> s.kind == "agent") model.ptySessions

        showLauncher =
            model.newAgentOpen || List.isEmpty agentSessions
    in
    if showLauncher then
        viewFullScreenAgentLauncher model agentSessions

    else
        let
            selected =
                case model.selectedAgentId of
                    Just sid ->
                        case List.head (List.filter (\s -> s.id == sid) agentSessions) of
                            Just found ->
                                Just found

                            Nothing ->
                                List.head agentSessions

                    Nothing ->
                        List.head agentSessions
        in
        div [ class "split-pane" ]
            [ viewAgentsSidebar model agentSessions (Maybe.map .id selected)
            , node "atlas-pane-resizer" [ attribute "axis" "x" ] []
            , viewActiveAgentTerminal model selected
            ]


viewFullScreenAgentLauncher : Model -> List PtySession -> Html Msg
viewFullScreenAgentLauncher model agentSessions =
    let
        hasExistingSessions =
            not (List.isEmpty agentSessions)

        runningCount =
            List.length (List.filter .running agentSessions)

        wsPath =
            model.workspace |> Maybe.map .path |> Maybe.withDefault "."

        canLaunch =
            String.trim model.newAgentCommand
                /= ""
                && (not model.newAgentUseWorktree || String.trim model.newAgentWorktreeBranch /= "")
    in
    div [ class "agent-launcher-screen" ]
        [ div [ class "main-header" ]
            [ div [ style "display" "flex", style "align-items" "center", style "gap" "10px", style "flex-wrap" "wrap" ]
                [ strong [ style "font-size" "14px" ] [ text "New CLI Agent Session" ]
                , span [ class "badge badge-accent" ] [ text "External CLI · Real PTY" ]
                , span [ class "mono", style "font-size" "12px", style "color" "var(--fg-muted)" ]
                    [ text wsPath ]
                ]
            , div [ style "display" "flex", style "align-items" "center", style "gap" "8px", style "flex-wrap" "wrap" ]
                (if hasExistingSessions then
                    [ span [ style "font-size" "12px", style "color" "var(--fg-muted)" ]
                        [ text
                            (String.fromInt (List.length agentSessions)
                                ++ " session(s) · "
                                ++ String.fromInt runningCount
                                ++ " running"
                            )
                        ]
                    , button
                        [ class "btn btn-sm"
                        , type_ "button"
                        , onClick (ToggleNewAgentForm False)
                        ]
                        [ text "← Back to Sessions" ]
                    ]

                 else
                    []
                )
            ]
        , div [ class "agent-launcher-scroll" ]
            [ Html.form [ class "agent-launcher-form", onSubmit SubmitSpawnAgent ]
                [ div []
                    [ h2 [ style "margin" "0 0 4px", style "font-size" "20px" ]
                        [ text "Start a CLI Coding Agent Session" ]
                    , p [ style "margin" "0", style "font-size" "13px", style "color" "var(--fg-muted)" ]
                        [ text "Atlas runs your installed CLI agent inside a real pseudo-terminal with live Git & .spec watching." ]
                    ]
                , div [ class "form-row" ]
                    [ span [ class "form-label" ] [ text "1. Choose CLI agent preset" ]
                    , div [ class "cli-preset-grid" ]
                        (List.map (viewCliPresetButton model.newAgentCliId) model.agentClis)
                    ]
                , div [ class "launcher-fields-grid" ]
                    [ div [ class "form-row" ]
                        [ span [ class "form-label" ] [ text "2. CLI command & flags" ]
                        , input
                            [ class "input mono"
                            , style "padding" "8px 11px"
                            , style "font-size" "13px"
                            , placeholder "e.g. agy, claude --continue, pi, opencode, codex…"
                            , value model.newAgentCommand
                            , onInput UpdateNewAgentCommand
                            ]
                            []
                        ]
                    , div [ class "form-row" ]
                        [ span [ class "form-label" ] [ text "Session title (optional)" ]
                        , input
                            [ class "input"
                            , style "padding" "8px 11px"
                            , style "font-size" "13px"
                            , placeholder "e.g. Spec rework · Git watcher"
                            , value model.newAgentTitle
                            , onInput UpdateNewAgentTitle
                            ]
                            []
                        ]
                    ]
                , div [ class "launcher-worktree-card" ]
                    [ div [ style "display" "flex", style "align-items" "center", style "justify-content" "space-between", style "gap" "12px", style "flex-wrap" "wrap" ]
                        [ label [ style "display" "flex", style "align-items" "center", style "gap" "8px", style "font-size" "13px", style "font-weight" "600", style "cursor" "pointer" ]
                            [ input
                                [ type_ "checkbox"
                                , checked model.newAgentUseWorktree
                                , onCheck ToggleNewAgentWorktree
                                ]
                                []
                            , text "Isolate in a dedicated Git worktree branch"
                            ]
                        , span [ class "mono", style "font-size" "11.5px", style "color" "var(--fg-muted)" ]
                            [ text
                                (if model.newAgentUseWorktree then
                                    "../.atlas-worktrees/"
                                        ++ (if String.trim model.newAgentWorktreeBranch == "" then
                                                "<branch>"

                                            else
                                                model.newAgentWorktreeBranch
                                           )

                                 else
                                    "Working directory: " ++ wsPath
                                )
                            ]
                        ]
                    , if model.newAgentUseWorktree then
                        div [ style "display" "flex", style "align-items" "center", style "gap" "10px", style "flex-wrap" "wrap" ]
                            [ span [ class "form-label", style "min-width" "120px" ]
                                [ text "Worktree branch:" ]
                            , input
                                [ class "input mono"
                                , style "flex" "1"
                                , style "min-width" "220px"
                                , placeholder "agent/feature-name"
                                , value model.newAgentWorktreeBranch
                                , onInput UpdateNewAgentWorktreeBranch
                                ]
                                []
                            ]

                      else
                        span [ style "font-size" "12px", style "color" "var(--fg-muted)" ]
                            [ text "Runs directly in the open workspace folder by default. Enable worktree isolation when running multiple agents in parallel." ]
                    ]
                , div [ class "launcher-prompt-section" ]
                    [ div [ style "display" "flex", style "justify-content" "space-between", style "align-items" "baseline", style "gap" "8px", style "flex-wrap" "wrap" ]
                        [ span [ class "form-label" ] [ text "3. Initial prompt or .spec handover (optional)" ]
                        , span [ style "font-size" "11.5px", style "color" "var(--fg-muted)" ]
                            [ text "Leave empty to open the interactive agent TUI directly, or enter a task to dispatch on startup." ]
                        ]
                    , textarea
                        [ class "textarea launcher-prompt-textarea"
                        , placeholder "Optional initial task or .spec rework handover sent to the CLI session once its PTY starts…"
                        , value model.newAgentInitialPrompt
                        , onInput UpdateNewAgentInitialPrompt
                        ]
                        []
                    ]
                , div [ class "launcher-footer" ]
                    [ viewDetectedClisInline model.agentClis
                    , div [ style "display" "flex", style "align-items" "center", style "gap" "8px" ]
                        [ if hasExistingSessions then
                            button
                                [ class "btn"
                                , type_ "button"
                                , onClick (ToggleNewAgentForm False)
                                ]
                                [ text "Cancel" ]

                          else
                            text ""
                        , button
                            [ class "btn btn-primary"
                            , style "padding" "7px 18px"
                            , style "font-size" "13px"
                            , type_ "submit"
                            , disabled (not canLaunch)
                            ]
                            [ text "Launch CLI Agent Session" ]
                        ]
                    ]
                ]
            ]
        ]


viewAgentsSidebar : Model -> List PtySession -> Maybe String -> Html Msg
viewAgentsSidebar model agentSessions selectedId =
    let
        runningCount =
            List.length (List.filter .running agentSessions)
    in
    aside [ class "side-column wide" ]
        [ div [ class "side-header" ]
            [ div [ class "side-title-row" ]
                [ span [ class "side-title" ]
                    [ text
                        ("Agent Sessions · "
                            ++ String.fromInt runningCount
                            ++ " running"
                        )
                    ]
                , button
                    [ class "btn btn-sm btn-primary"
                    , onClick (ToggleNewAgentForm True)
                    ]
                    [ text "+ New Session" ]
                ]
            ]
        , div [ class "side-scroll" ]
            (List.map (viewSessionRow selectedId) agentSessions)
        , viewDetectedClisFooter model.agentClis
        ]


viewCliPresetButton : String -> AgentCliPreset -> Html Msg
viewCliPresetButton selectedCliId preset =
    button
        [ type_ "button"
        , class
            ("cli-preset-btn"
                ++ (if selectedCliId == preset.id then
                        " selected"

                    else
                        ""
                   )
            )
        , onClick (SelectNewAgentCli preset.id)
        ]
        [ div [ style "display" "flex", style "justify-content" "space-between", style "align-items" "center", style "width" "100%", style "gap" "6px" ]
            [ strong [ style "font-size" "13.5px" ] [ text preset.name ]
            , if preset.id == "custom" then
                span [ class "badge" ] [ text "any CLI" ]

              else if preset.installed then
                span [ class "badge badge-success" ] [ text "ready" ]

              else
                span [ class "badge" ] [ text "not on PATH" ]
            ]
        , span [ class "mono", style "font-size" "12px", style "color" "var(--accent)" ]
            [ text
                (if preset.command == "" then
                    "custom command"

                 else
                    preset.command
                )
            ]
        , span [ style "font-size" "11.5px", style "color" "var(--fg-muted)", style "line-height" "1.35" ]
            [ text preset.description ]
        ]


viewSessionRow : Maybe String -> PtySession -> Html Msg
viewSessionRow selectedId sess =
    let
        isSelected =
            selectedId == Just sess.id
    in
    button
        [ class
            ("agent-session-card"
                ++ (if isSelected then
                        " selected"

                    else
                        ""
                   )
            )
        , onClick (SelectAgentSession sess.id)
        ]
        [ div [ style "display" "flex", style "justify-content" "space-between", style "align-items" "center", style "gap" "6px", style "width" "100%" ]
            [ div [ style "display" "flex", style "align-items" "center", style "gap" "6px", style "min-width" "0" ]
                [ span
                    [ style "width" "8px"
                    , style "height" "8px"
                    , style "border-radius" "50%"
                    , style "flex-shrink" "0"
                    , style "background"
                        (if sess.running then
                            "var(--success)"

                         else
                            "var(--fg-subtle)"
                        )
                    ]
                    []
                , strong [ style "overflow" "hidden", style "text-overflow" "ellipsis", style "white-space" "nowrap" ]
                    [ text sess.title ]
                ]
            , span [ class "badge mono" ] [ text sess.cliId ]
            ]
        , div [ style "display" "flex", style "justify-content" "space-between", style "align-items" "center", style "gap" "6px", style "width" "100%" ]
            [ span [ class "mono", style "font-size" "11px", style "color" "var(--fg-muted)", style "overflow" "hidden", style "text-overflow" "ellipsis", style "white-space" "nowrap" ]
                [ text sess.command ]
            , case sess.worktreeBranch of
                Just br ->
                    span [ class "badge badge-done" ] [ text ("⎇ " ++ br) ]

                Nothing ->
                    if sess.running then
                        span [ class "badge badge-success" ] [ text "running" ]

                    else
                        span [ class "badge" ]
                            [ text
                                ("exited"
                                    ++ (sess.exitCode
                                            |> Maybe.map (\c -> " (" ++ String.fromInt c ++ ")")
                                            |> Maybe.withDefault ""
                                       )
                                )
                            ]
            ]
        ]


viewDetectedClisInline : List AgentCliPreset -> Html Msg
viewDetectedClisInline presets =
    let
        known =
            List.filter (\p -> p.id /= "custom") presets
    in
    div [ style "display" "flex", style "gap" "6px", style "flex-wrap" "wrap", style "align-items" "center" ]
        (span [ style "font-size" "11.5px", style "color" "var(--fg-muted)", style "font-weight" "600" ]
            [ text "Detected CLIs:" ]
            :: List.map viewCliStatusBadge known
        )


viewDetectedClisFooter : List AgentCliPreset -> Html Msg
viewDetectedClisFooter presets =
    let
        known =
            List.filter (\p -> p.id /= "custom") presets
    in
    div [ style "padding" "8px 10px", style "border-top" "1px solid var(--border)", style "background" "var(--bg-inset)", style "display" "flex", style "gap" "6px", style "flex-wrap" "wrap", style "align-items" "center" ]
        (span [ style "font-size" "11px", style "color" "var(--fg-muted)", style "font-weight" "600" ]
            [ text "CLIs:" ]
            :: List.map viewCliStatusBadge known
        )


viewCliStatusBadge : AgentCliPreset -> Html Msg
viewCliStatusBadge p =
    span
        [ class
            (if p.installed then
                "badge badge-success mono"

             else
                "badge mono"
            )
        , title (Maybe.withDefault "Not detected on PATH" p.resolvedPath)
        ]
        [ text
            (p.command
                ++ (if p.installed then
                        " ✓"

                    else
                        ""
                   )
            )
        ]


viewActiveAgentTerminal : Model -> Maybe PtySession -> Html Msg
viewActiveAgentTerminal model selectedOpt =
    div [ class "main-column" ]
        (case selectedOpt of
            Nothing ->
                [ div [ class "empty-state" ]
                    [ h3 [] [ text "No CLI agent session selected" ]
                    , button [ class "btn btn-primary", onClick (ToggleNewAgentForm True) ]
                        [ text "+ New CLI Agent Session" ]
                    ]
                ]

            Just sess ->
                let
                    isSeparateWorktree =
                        (model.workspace |> Maybe.map .path) /= Just sess.cwd
                in
                [ div [ class "main-header" ]
                    [ div [ style "display" "flex", style "align-items" "center", style "gap" "8px", style "flex-wrap" "wrap" ]
                        [ strong [] [ text sess.title ]
                        , span [ class "badge mono" ] [ text sess.command ]
                        , case sess.worktreeBranch of
                            Just br ->
                                span [ class "badge badge-done" ] [ text ("worktree: " ++ br) ]

                            Nothing ->
                                span [ class "mono", style "font-size" "11.5px", style "color" "var(--fg-muted)" ]
                                    [ text sess.cwd ]
                        , if sess.running then
                            span [ class "badge badge-success" ] [ text "PTY running" ]

                          else
                            span [ class "badge badge-attention" ]
                                [ text
                                    ("Exited"
                                        ++ (sess.exitCode
                                                |> Maybe.map (\c -> " (" ++ String.fromInt c ++ ")")
                                                |> Maybe.withDefault ""
                                           )
                                    )
                                ]
                        ]
                    , div [ style "display" "flex", style "align-items" "center", style "gap" "6px", style "flex-wrap" "wrap" ]
                        [ if isSeparateWorktree then
                            button
                                [ class "btn btn-sm"
                                , onClick (SubmitOpenWorkspace sess.cwd)
                                , title ("Open worktree " ++ sess.cwd ++ " in Atlas")
                                ]
                                [ text "Open Worktree in Atlas" ]

                          else
                            text ""
                        , button [ class "btn btn-sm", onClick (ClearTerminal sess.id) ]
                            [ text "Clear" ]
                        , if sess.running then
                            button [ class "btn btn-sm btn-danger", onClick (StopPtySession sess.id) ]
                                [ text "Stop" ]

                          else
                            button [ class "btn btn-sm btn-primary", onClick (RestartAgentSession sess) ]
                                [ text "Restart" ]
                        , button [ class "btn btn-sm", onClick (ClosePtySession sess.id) ]
                            [ text "Close" ]
                        ]
                    ]
                , div [ class "terminal-body" ]
                    [ node "atlas-terminal"
                        [ property "sessionId" (Encode.string sess.id) ]
                        []
                    ]
                , Html.form [ class "agent-prompt-bar", onSubmit (SubmitAgentQuickPrompt sess.id) ]
                    [ input
                        [ class "input"
                        , style "flex" "1"
                        , placeholder
                            (if sess.running then
                                "Type directly in the terminal above, or paste a multi-line prompt / .spec instruction here…"

                             else
                                "Session has exited — click Restart above to start a fresh PTY."
                            )
                        , disabled (not sess.running)
                        , value model.agentQuickPrompt
                        , onInput UpdateAgentQuickPrompt
                        ]
                        []
                    , button
                        [ class "btn btn-sm btn-primary"
                        , type_ "submit"
                        , disabled (not sess.running || String.trim model.agentQuickPrompt == "")
                        ]
                        [ text "Paste & Send" ]
                    ]
                ]
        )
