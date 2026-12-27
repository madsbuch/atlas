module View.TerminalDock exposing (viewTerminalDock)

-- Multi-tab bottom built-in shell terminal dock (`Ctrl+\`` / `Cmd+\``).
-- Spec: APP-5, TRM-1, TRM-2, TRM-3, TRM-4

import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Events exposing (onClick, stopPropagationOn)
import Json.Decode as Decode
import Json.Encode as Encode
import Types exposing (..)


viewTerminalDock : Model -> Html Msg
viewTerminalDock model =
    if not model.terminalDockOpen then
        text ""

    else
        let
            shellTabs =
                List.filter (\s -> s.kind == "terminal") model.ptySessions

            activeId =
                case model.activeTerminalId of
                    Just aid ->
                        if List.any (\s -> s.id == aid) shellTabs then
                            Just aid

                        else
                            List.head shellTabs |> Maybe.map .id

                    Nothing ->
                        List.head shellTabs |> Maybe.map .id

            activeSession =
                activeId
                    |> Maybe.andThen (\aid -> List.head (List.filter (\s -> s.id == aid) shellTabs))
        in
        section [ class "terminal-dock", attribute "aria-label" "Built-in workspace terminal" ]
            [ node "atlas-pane-resizer" [ attribute "axis" "y" ] []
            , div [ class "terminal-tabbar" ]
                [ div [ class "terminal-tabs" ]
                    (List.map (viewTab activeId) shellTabs
                        ++ [ button
                                [ class "btn btn-sm"
                                , onClick SpawnShellTab
                                , title "Open another shell terminal tab"
                                ]
                                [ text "+ Shell" ]
                           ]
                    )
                , div [ style "display" "flex", style "align-items" "center", style "gap" "6px" ]
                    [ case activeSession of
                        Just sess ->
                            span [ class "mono", style "font-size" "11px", style "color" "var(--fg-muted)" ]
                                [ text sess.cwd ]

                        Nothing ->
                            text ""
                    , case activeSession of
                        Just sess ->
                            button
                                [ class "btn btn-sm"
                                , onClick (ClearTerminal sess.id)
                                ]
                                [ text "Clear" ]

                        Nothing ->
                            text ""
                    , button
                        [ class "btn btn-sm"
                        , onClick ToggleTerminalDock
                        , title "Collapse terminal dock (Ctrl+` / Cmd+`)"
                        ]
                        [ text "▾ Hide" ]
                    ]
                ]
            , div [ class "terminal-body" ]
                [ case activeSession of
                    Nothing ->
                        div [ class "empty-state", style "padding" "16px" ]
                            [ p [] [ text "No shell tabs open." ]
                            , button [ class "btn btn-sm btn-primary", onClick SpawnShellTab ]
                                [ text "Start Shell" ]
                            ]

                    Just sess ->
                        node "atlas-terminal"
                            [ property "sessionId" (Encode.string sess.id) ]
                            []
                ]
            ]


viewTab : Maybe String -> PtySession -> Html Msg
viewTab activeId sess =
    let
        isActive =
            activeId == Just sess.id

        dotColor =
            if sess.running then
                "var(--success)"

            else
                "var(--fg-subtle)"
    in
    div
        [ class
            ("term-tab"
                ++ (if isActive then
                        " active"

                    else
                        ""
                   )
            )
        , onClick (SelectTerminalTab sess.id)
        ]
        [ span
            [ style "width" "7px"
            , style "height" "7px"
            , style "border-radius" "50%"
            , style "background" dotColor
            ]
            []
        , span [ class "mono" ] [ text sess.title ]
        , button
            [ class "term-tab-close"
            , title "Close terminal tab"
            , stopPropagationOn "click" (Decode.succeed ( ClosePtySession sess.id, True ))
            ]
            [ text "×" ]
        ]
