module View.ExtensionsView exposing (viewExtensionsSurface)

-- VS Code Extensions surface (`Ctrl+5` / `Cmd+5`): Open VSX Registry search,
-- `.vsix` package installer, `~/.vscode/extensions` importer, color theme
-- switcher, interactive extension settings, command runner, and live Extension
-- Host output console.
-- Spec: APP-4, APP-5, EXT-1, EXT-2, EXT-3, EXT-4, EXT-5

import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Events exposing (onCheck, onClick, onInput, onSubmit)
import Types exposing (..)


viewExtensionsSurface : Model -> Html Msg
viewExtensionsSurface model =
    let
        installed =
            model.extensionsSnapshot |> Maybe.map .extensions |> Maybe.withDefault []

        selectedExt =
            case model.selectedExtensionId of
                Just selId ->
                    case List.head (List.filter (\e -> e.id == selId) installed) of
                        Just found ->
                            Just found

                        Nothing ->
                            List.head installed

                Nothing ->
                    List.head installed
    in
    div [ class "split-pane" ]
        [ viewExtensionsSidebar model installed (Maybe.map .id selectedExt)
        , node "atlas-pane-resizer" [ attribute "axis" "x" ] []
        , viewExtensionDetailMain model installed selectedExt
        ]


viewExtensionsSidebar : Model -> List InstalledExtension -> Maybe String -> Html Msg
viewExtensionsSidebar model installed selectedId =
    let
        installedIds =
            List.map .id installed
    in
    aside [ class "side-column" ]
        [ div [ class "side-header" ]
            [ div [ class "side-title-row" ]
                [ span [ class "side-title" ]
                    [ text ("VS Code Extensions (" ++ String.fromInt (List.length installed) ++ ")") ]
                , button
                    [ class
                        ("btn btn-sm"
                            ++ (if model.extOutputOpen then
                                    " btn-active"

                                else
                                    ""
                               )
                        )
                    , onClick (ToggleExtOutput (not model.extOutputOpen))
                    , title "Show Extension Host output logs"
                    ]
                    [ text "Host Logs" ]
                ]
            , div [ style "display" "flex", style "gap" "4px" ]
                [ button
                    [ class
                        ("btn btn-sm"
                            ++ (if model.extensionsTab == InstalledExtensionsTab then
                                    " btn-active"

                                else
                                    ""
                               )
                        )
                    , style "flex" "1"
                    , style "justify-content" "center"
                    , onClick (SetExtensionsTab InstalledExtensionsTab)
                    ]
                    [ text ("Installed (" ++ String.fromInt (List.length installed) ++ ")") ]
                , button
                    [ class
                        ("btn btn-sm"
                            ++ (if model.extensionsTab == MarketplaceExtensionsTab then
                                    " btn-active"

                                else
                                    ""
                               )
                        )
                    , style "flex" "1"
                    , style "justify-content" "center"
                    , onClick (SetExtensionsTab MarketplaceExtensionsTab)
                    ]
                    [ text "Open VSX" ]
                ]
            , div [ style "display" "flex", style "gap" "4px", style "flex-wrap" "wrap" ]
                [ button
                    [ class "btn btn-sm"
                    , onClick ImportLocalVsCodeExts
                    , title "Import installed extensions from ~/.vscode/extensions or ~/.cursor/extensions"
                    ]
                    [ text "Import ~/.vscode" ]
                , button
                    [ class "btn btn-sm"
                    , onClick (ToggleVsixPathForm (not model.vsixInstallOpen))
                    , title "Install from a local .vsix file path"
                    ]
                    [ text "+ .vsix" ]
                , button
                    [ class "btn btn-sm"
                    , onClick InstallStarterExtensionPack
                    , title "Install built-in Tokyo Night & Spec Companion VS Code extension"
                    ]
                    [ text "+ Starter Pack" ]
                ]
            , if model.vsixInstallOpen then
                Html.form [ onSubmit SubmitInstallVsixPath, style "display" "flex", style "gap" "6px" ]
                    [ input
                        [ class "input mono"
                        , style "flex" "1"
                        , placeholder "/path/to/extension.vsix"
                        , value model.vsixPathInput
                        , onInput UpdateVsixPathInput
                        ]
                        []
                    , button [ class "btn btn-sm btn-primary", type_ "submit" ] [ text "Install" ]
                    ]

              else
                text ""
            , if model.extensionsTab == MarketplaceExtensionsTab then
                Html.form [ onSubmit SubmitMarketplaceSearch, style "display" "flex", style "gap" "6px" ]
                    [ input
                        [ class "input"
                        , style "flex" "1"
                        , placeholder "Search Open VSX (dracula, elm, rust, prettier)…"
                        , value model.marketplaceQuery
                        , onInput UpdateMarketplaceQuery
                        ]
                        []
                    , button [ class "btn btn-sm btn-primary", type_ "submit" ] [ text "Search" ]
                    ]

              else
                text ""
            ]
        , div [ class "side-scroll" ]
            (case model.extensionsTab of
                InstalledExtensionsTab ->
                    if List.isEmpty installed then
                        [ div [ style "padding" "18px 12px", style "text-align" "center", style "color" "var(--fg-muted)", style "font-size" "12.5px" ]
                            [ p [] [ text "No VS Code extensions installed in Atlas yet." ]
                            , div [ style "display" "flex", style "flex-direction" "column", style "gap" "8px" ]
                                [ button [ class "btn btn-primary", style "justify-content" "center", onClick InstallStarterExtensionPack ]
                                    [ text "+ Install Tokyo Night & Spec Companion" ]
                                , button [ class "btn", style "justify-content" "center", onClick (SetExtensionsTab MarketplaceExtensionsTab) ]
                                    [ text "Browse Open VSX Marketplace" ]
                                , button [ class "btn", style "justify-content" "center", onClick ImportLocalVsCodeExts ]
                                    [ text "Import from ~/.vscode/extensions" ]
                                ]
                            ]
                        ]

                    else
                        List.map (viewInstalledRow selectedId) installed

                MarketplaceExtensionsTab ->
                    if model.marketplaceLoading then
                        [ div [ style "padding" "18px", style "text-align" "center", style "color" "var(--fg-muted)" ]
                            [ text "Searching Open VSX Registry…" ]
                        ]

                    else if List.isEmpty model.marketplaceResults then
                        [ div [ style "padding" "18px", style "text-align" "center", style "color" "var(--fg-muted)" ]
                            [ text "Enter a query and press Search to browse Open VSX extensions." ]
                        ]

                    else
                        List.map (viewMarketplaceCard installedIds) model.marketplaceResults
            )
        ]


viewInstalledRow : Maybe String -> InstalledExtension -> Html Msg
viewInstalledRow selectedId ext =
    button
        [ class
            ("agent-session-card"
                ++ (if selectedId == Just ext.id then
                        " selected"

                    else
                        ""
                   )
            )
        , onClick (SelectExtension ext.id)
        ]
        [ div [ style "display" "flex", style "align-items" "center", style "justify-content" "space-between", style "gap" "8px", style "width" "100%" ]
            [ div [ style "display" "flex", style "align-items" "center", style "gap" "8px", style "min-width" "0" ]
                [ viewExtIconSmall ext.iconDataUrl ext.displayName
                , div [ style "min-width" "0" ]
                    [ strong [ style "display" "block", style "overflow" "hidden", style "text-overflow" "ellipsis", style "white-space" "nowrap" ]
                        [ text ext.displayName ]
                    , span [ class "mono", style "font-size" "11px", style "color" "var(--fg-muted)" ]
                        [ text (ext.id ++ " · v" ++ ext.version) ]
                    ]
                ]
            , if not ext.enabled then
                span [ class "badge" ] [ text "off" ]

              else if ext.activeInHost then
                span [ class "badge badge-success" ] [ text "active" ]

              else
                span [ class "badge badge-accent" ] [ text "ready" ]
            ]
        ]


viewMarketplaceCard : List String -> MarketplaceExtension -> Html Msg
viewMarketplaceCard installedIds item =
    let
        alreadyInstalled =
            List.any (\id -> String.toLower id == String.toLower item.id) installedIds
    in
    div [ class "agent-session-card", style "cursor" "default" ]
        [ div [ style "display" "flex", style "justify-content" "space-between", style "align-items" "flex-start", style "gap" "8px", style "width" "100%" ]
            [ div [ style "min-width" "0" ]
                [ strong [ style "display" "block" ] [ text item.displayName ]
                , span [ class "mono", style "font-size" "11px", style "color" "var(--fg-muted)" ]
                    [ text (item.id ++ " · v" ++ item.version) ]
                ]
            , if alreadyInstalled then
                span [ class "badge badge-success" ] [ text "installed" ]

              else
                button
                    [ class "btn btn-sm btn-primary"
                    , onClick (InstallMarketplaceExt item)
                    ]
                    [ text "Install" ]
            ]
        , if item.description /= "" then
            div [ style "font-size" "11.5px", style "color" "var(--fg-muted)", style "line-height" "1.35" ]
                [ text item.description ]

          else
            text ""
        ]


viewExtIconSmall : Maybe String -> String -> Html msg
viewExtIconSmall iconOpt titleText =
    case iconOpt of
        Just url ->
            img
                [ src url
                , alt titleText
                , style "width" "26px"
                , style "height" "26px"
                , style "border-radius" "6px"
                , style "flex-shrink" "0"
                ]
                []

        Nothing ->
            span
                [ class "badge badge-accent mono"
                , style "width" "26px"
                , style "height" "26px"
                , style "justify-content" "center"
                , style "border-radius" "6px"
                , style "flex-shrink" "0"
                ]
                [ text (String.toUpper (String.left 1 titleText)) ]


viewExtensionDetailMain : Model -> List InstalledExtension -> Maybe InstalledExtension -> Html Msg
viewExtensionDetailMain model installed selectedOpt =
    let
        hostRuntimeLabel =
            model.extensionsSnapshot
                |> Maybe.andThen .hostRuntime
                |> Maybe.withDefault "none detected"
    in
    div [ class "main-column" ]
        [ div [ class "main-header" ]
            [ div [ style "display" "flex", style "align-items" "center", style "gap" "8px", style "flex-wrap" "wrap" ]
                [ strong [] [ text "VS Code Extension Host" ]
                , span [ class "badge badge-success mono" ]
                    [ text ("runtime: " ++ hostRuntimeLabel) ]
                , span [ style "font-size" "12px", style "color" "var(--fg-muted)" ]
                    [ text
                        (String.fromInt (List.length (List.filter .activeInHost installed))
                            ++ " active runtime · "
                            ++ String.fromInt (List.length (List.filter .enabled installed))
                            ++ " enabled"
                        )
                    ]
                ]
            , div [ style "display" "flex", style "gap" "6px" ]
                [ button [ class "btn btn-sm", onClick (ToggleCommandPalette True) ]
                    [ text "Command Palette (Ctrl+Shift+P)" ]
                ]
            ]
        , div [ class "main-scroll padded" ]
            [ case selectedOpt of
                Nothing ->
                    div [ class "empty-state" ]
                        [ h3 [] [ text "Bring Your VS Code Extensions into Atlas" ]
                        , p []
                            [ text "Install extensions from the Open VSX Registry, load any local "
                            , code [ class "spec-code-chip" ] [ text ".vsix" ]
                            , text " archive, or import your existing "
                            , code [ class "spec-code-chip" ] [ text "~/.vscode/extensions" ]
                            , text " folder. Color themes, snippets, commands, settings, inline diagnostics, hovers, completions, and webviews run live."
                            ]
                        , div [ style "display" "flex", style "gap" "10px", style "justify-content" "center", style "flex-wrap" "wrap" ]
                            [ button [ class "btn btn-primary", onClick InstallStarterExtensionPack ]
                                [ text "+ Install Tokyo Night & Spec Companion" ]
                            , button [ class "btn", onClick (SetExtensionsTab MarketplaceExtensionsTab) ]
                                [ text "Search Open VSX Marketplace" ]
                            , button [ class "btn", onClick ImportLocalVsCodeExts ]
                                [ text "Import ~/.vscode/extensions" ]
                            ]
                        ]

                Just ext ->
                    viewSelectedExtensionBody model ext
            ]
        , if model.extOutputOpen then
            div [ style "height" "190px", style "border-top" "1px solid var(--border)", style "background" "var(--bg-inset)", style "display" "flex", style "flex-direction" "column" ]
                [ div [ class "terminal-tabbar" ]
                    [ strong [ style "font-size" "12px" ] [ text "Extension Host Output Logs" ]
                    , button [ class "btn btn-sm", onClick (ToggleExtOutput False) ] [ text "Hide" ]
                    ]
                , pre [ class "mono", style "margin" "0", style "padding" "10px 14px", style "overflow-y" "auto", style "flex" "1", style "font-size" "11.5px" ]
                    [ text
                        (if List.isEmpty model.extOutputLines then
                            "Extension Host ready. Activate or run an extension command to view output."

                         else
                            String.join "\n" model.extOutputLines
                        )
                    ]
                ]

          else
            text ""
        ]


viewSelectedExtensionBody : Model -> InstalledExtension -> Html Msg
viewSelectedExtensionBody model ext =
    div [ class "spec-container" ]
        [ div [ class "entry-card" ]
            [ div [ style "display" "flex", style "justify-content" "space-between", style "align-items" "flex-start", style "gap" "16px", style "flex-wrap" "wrap" ]
                [ div [ style "display" "flex", style "gap" "14px", style "align-items" "center" ]
                    [ viewExtIconSmall ext.iconDataUrl ext.displayName
                    , div []
                        [ h2 [ style "margin" "0 0 4px", style "font-size" "20px" ] [ text ext.displayName ]
                        , div [ style "display" "flex", style "gap" "8px", style "align-items" "center", style "flex-wrap" "wrap" ]
                            [ span [ class "mono", style "color" "var(--fg-muted)" ] [ text ext.id ]
                            , span [ class "badge mono" ] [ text ("v" ++ ext.version) ]
                            , if not ext.enabled then
                                span [ class "badge" ] [ text "Disabled" ]

                              else if ext.activeInHost then
                                span [ class "badge badge-success" ] [ text "Active in Extension Host" ]

                              else if ext.hasRuntime then
                                span [ class "badge badge-attention" ] [ text "Runtime extension" ]

                              else
                                span [ class "badge badge-accent" ] [ text "Declarative (Themes / Snippets)" ]
                            ]
                        ]
                    ]
                , div [ style "display" "flex", style "gap" "8px" ]
                    [ button
                        [ class
                            (if ext.enabled then
                                "btn"

                             else
                                "btn btn-primary"
                            )
                        , onClick (ToggleExtensionEnabled ext.id (not ext.enabled))
                        ]
                        [ text
                            (if ext.enabled then
                                "Disable"

                             else
                                "Enable"
                            )
                        ]
                    , button
                        [ class "btn btn-danger"
                        , onClick (UninstallExtension ext.id)
                        ]
                        [ text "Uninstall" ]
                    ]
                ]
            , if ext.description /= "" then
                p [ style "margin" "12px 0 6px", style "color" "var(--fg)" ] [ text ext.description ]

              else
                text ""
            , div [ class "mono", style "font-size" "11.5px", style "color" "var(--fg-muted)" ]
                [ text ("Installed in: " ++ ext.installPath ++ " · Snippets: " ++ String.fromInt ext.snippetsCount) ]
            , case ext.activationError of
                Just err ->
                    div [ class "banner banner-danger", style "margin-top" "10px" ]
                        [ text ("Activation error: " ++ err) ]

                Nothing ->
                    text ""
            ]
        , if List.isEmpty ext.themes then
            text ""

          else
            div [ class "entry-card" ]
                [ h3 [ style "margin" "0 0 10px", style "font-size" "14px" ] [ text "Contributed Color Themes" ]
                , div [ style "display" "flex", style "gap" "8px", style "flex-wrap" "wrap" ]
                    (List.map
                        (\th ->
                            let
                                isActive =
                                    model.theme == th.id
                            in
                            button
                                [ class
                                    ("btn"
                                        ++ (if isActive then
                                                " btn-primary"

                                            else
                                                ""
                                           )
                                    )
                                , disabled (not ext.enabled)
                                , onClick (SetTheme th.id)
                                ]
                                [ text
                                    (if isActive then
                                        "✓ Active Theme: " ++ th.label

                                     else
                                        "Apply Theme: " ++ th.label
                                    )
                                ]
                        )
                        ext.themes
                    )
                ]
        , if List.isEmpty ext.commands then
            text ""

          else
            div [ class "entry-card" ]
                [ h3 [ style "margin" "0 0 10px", style "font-size" "14px" ] [ text "Contributed Commands" ]
                , div [ style "display" "flex", style "flex-direction" "column", style "gap" "6px" ]
                    (List.map
                        (\c ->
                            div [ style "display" "flex", style "justify-content" "space-between", style "align-items" "center", style "gap" "10px" ]
                                [ div []
                                    [ strong []
                                        [ text
                                            ((c.category |> Maybe.map (\cat -> cat ++ ": ") |> Maybe.withDefault "")
                                                ++ c.title
                                            )
                                        ]
                                    , span [ class "mono", style "margin-left" "8px", style "font-size" "11.5px", style "color" "var(--fg-muted)" ]
                                        [ text c.command ]
                                    ]
                                , button
                                    [ class "btn btn-sm"
                                    , disabled (not ext.enabled)
                                    , onClick (ExecuteExtCommand c.command)
                                    ]
                                    [ text "Run" ]
                                ]
                        )
                        ext.commands
                    )
                ]
        , if List.isEmpty ext.settings then
            text ""

          else
            div [ class "entry-card" ]
                [ h3 [ style "margin" "0 0 10px", style "font-size" "14px" ] [ text "Extension Settings" ]
                , div [ style "display" "flex", style "flex-direction" "column", style "gap" "12px" ]
                    (List.map viewSettingControl ext.settings)
                ]
        ]


viewSettingControl : ExtSetting -> Html Msg
viewSettingControl setting =
    div [ style "padding-bottom" "10px", style "border-bottom" "1px solid var(--border-muted)" ]
        [ div [ style "display" "flex", style "justify-content" "space-between", style "align-items" "center", style "gap" "12px", style "flex-wrap" "wrap" ]
            [ span [ class "mono", style "font-weight" "600" ] [ text setting.key ]
            , if setting.valueType == "boolean" then
                label [ style "display" "inline-flex", style "align-items" "center", style "gap" "6px", style "cursor" "pointer" ]
                    [ input
                        [ type_ "checkbox"
                        , checked setting.boolValue
                        , onCheck (UpdateExtSettingBool setting.key)
                        ]
                        []
                    , text
                        (if setting.boolValue then
                            "Enabled"

                         else
                            "Disabled"
                        )
                    ]

              else if not (List.isEmpty setting.enumValues) then
                select
                    [ class "select"
                    , value setting.currentDisplay
                    , onInput (UpdateExtSettingString setting.key)
                    ]
                    (List.map (\opt -> option [ value opt ] [ text opt ]) setting.enumValues)

              else
                input
                    [ class "input mono"
                    , style "min-width" "200px"
                    , value setting.currentDisplay
                    , onInput (UpdateExtSettingString setting.key)
                    ]
                    []
            ]
        , if setting.description /= "" then
            div [ style "margin-top" "4px", style "font-size" "12px", style "color" "var(--fg-muted)" ]
                [ text setting.description ]

          else
            text ""
        ]
