module View.FilesView exposing (rankFiles, viewFilesSurface, viewQuickJumpModal)

-- Workspace file explorer tree, quick-jump modal (`Ctrl+P` / `Cmd+P`),
-- interactive Image Viewer (`PNG`, `JPEG`, `GIF`, `WEBP`, `SVG`, `ICO`, `BMP`, `AVIF`),
-- and `<atlas-editor>` CodeMirror 6 host with right-hand Canvas Minimap,
-- Git gutter markers, VS Code Extension diagnostics, and disk-conflict safety.
-- Spec: APP-5, FIL-1, FIL-2, FIL-3, FIL-4, FIL-5, FIL-6, FIL-7, FIL-8, FIL-9, FIL-10, FIL-11, EXT-4

import Decoders
import Dict
import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Events exposing (on, onClick, onInput, onSubmit)
import Json.Decode as Decode
import Json.Encode as Encode
import Set exposing (Set)
import Types exposing (..)


viewFilesSurface : Model -> Html Msg
viewFilesSurface model =
    div [ class "split-pane" ]
        [ viewExplorerSidebar model
        , node "atlas-pane-resizer" [ attribute "axis" "x" ] []
        , viewEditorMain model
        ]


viewExplorerSidebar : Model -> Html Msg
viewExplorerSidebar model =
    let
        flat =
            model.fileTree |> Maybe.map .flatFiles |> Maybe.withDefault []

        filteredFlat =
            if String.trim model.fileFilter == "" then
                []

            else
                rankFiles model.fileFilter flat
    in
    aside [ class "side-column" ]
        [ div [ class "side-header" ]
            [ div [ class "side-title-row" ]
                [ span [ class "side-title" ]
                    [ text
                        ("Files"
                            ++ (case model.fileTree of
                                    Just ft ->
                                        " (" ++ String.fromInt ft.totalFiles ++ ")"

                                    Nothing ->
                                        ""
                               )
                        )
                    ]
                , div [ style "display" "flex", style "gap" "4px" ]
                    [ button
                        [ class
                            ("btn btn-sm"
                                ++ (if model.includeIgnored then
                                        " btn-active"

                                    else
                                        ""
                                   )
                            )
                        , onClick ToggleIncludeIgnored
                        , title "Include .gitignore-matched files"
                        ]
                        [ text "Ignored" ]
                    , button
                        [ class "btn btn-sm"
                        , onClick (ToggleNewFileForm (not model.newFileOpen))
                        , title "Create a new file in the workspace"
                        ]
                        [ text "+ File" ]
                    ]
                ]
            , Html.form [ onSubmit SubmitFileFilter, style "display" "flex" ]
                [ input
                    [ class "input"
                    , style "width" "100%"
                    , placeholder "Filter files (Enter opens top match)…"
                    , value model.fileFilter
                    , onInput UpdateFileFilter
                    ]
                    []
                ]
            , if model.newFileOpen then
                Html.form [ onSubmit SubmitCreateFile, style "display" "flex", style "gap" "6px" ]
                    [ input
                        [ class "input mono"
                        , style "flex" "1"
                        , placeholder "src/new_file.rs"
                        , value model.newFilePathInput
                        , onInput UpdateNewFilePath
                        ]
                        []
                    , button [ class "btn btn-sm btn-primary", type_ "submit" ] [ text "Create" ]
                    ]

              else
                text ""
            ]
        , div [ class "side-scroll" ]
            (if String.trim model.fileFilter /= "" then
                if List.isEmpty filteredFlat then
                    [ div [ style "padding" "16px", style "color" "var(--fg-muted)", style "text-align" "center" ]
                        [ text "No matching files." ]
                    ]

                else
                    List.map (viewFilteredFileRow (Maybe.map .path model.activeBuffer)) filteredFlat

             else
                case model.fileTree of
                    Nothing ->
                        [ div [ style "padding" "16px", style "color" "var(--fg-muted)" ] [ text "Loading workspace files…" ] ]

                    Just ft ->
                        List.concatMap (viewTreeNode 0 model.expandedDirs (Maybe.map .path model.activeBuffer)) ft.tree
            )
        ]


viewTreeNode : Int -> Set String -> Maybe String -> FileTreeNode -> List (Html Msg)
viewTreeNode depth expanded activePath node =
    let
        padLeft =
            String.fromInt (8 + depth * 14) ++ "px"
    in
    if node.isDir then
        let
            isOpen =
                Set.member node.path expanded

            (FileTreeChildren kids) =
                node.children

            headerRow =
                button
                    [ class
                        ("tree-row"
                            ++ (if node.ignored then
                                    " ignored"

                                else
                                    ""
                               )
                        )
                    , style "padding-left" padLeft
                    , onClick (ToggleFolder node.path)
                    ]
                    [ span [ class "tree-chevron" ]
                        [ text
                            (if isOpen then
                                "▾"

                             else
                                "▸"
                            )
                        ]
                    , span [ class "tree-name", style "font-weight" "600" ] [ text node.name ]
                    , if node.hasChanges then
                        span [ class "tree-dot", title "Contains uncommitted Git changes" ] []

                      else
                        text ""
                    ]
        in
        if isOpen then
            headerRow :: List.concatMap (viewTreeNode (depth + 1) expanded activePath) kids

        else
            [ headerRow ]

    else
        [ button
            [ class
                ("tree-row"
                    ++ (if activePath == Just node.path then
                            " selected"

                        else
                            ""
                       )
                    ++ (if node.ignored then
                            " ignored"

                        else
                            ""
                       )
                )
            , style "padding-left" padLeft
            , onClick (OpenFile node.path 0)
            ]
            [ span [ class "tree-chevron" ]
                [ text
                    (if isImageFilename node.name then
                        "🖼"

                     else
                        "·"
                    )
                ]
            , span [ class "tree-name" ] [ text node.name ]
            , viewStatusBadge node.gitStatus
            ]
        ]


isImageFilename : String -> Bool
isImageFilename name =
    let
        low =
            String.toLower name
    in
    List.any (\ext -> String.endsWith ext low)
        [ ".png", ".jpg", ".jpeg", ".gif", ".webp", ".svg", ".ico", ".bmp", ".avif" ]


viewFilteredFileRow : Maybe String -> FlatFileEntry -> Html Msg
viewFilteredFileRow activePath entry =
    button
        [ class
            ("tree-row"
                ++ (if activePath == Just entry.path then
                        " selected"

                    else
                        ""
                   )
            )
        , onClick (OpenFile entry.path 0)
        ]
        [ div [ style "flex" "1", style "overflow" "hidden" ]
            [ div [ style "font-weight" "600", style "overflow" "hidden", style "text-overflow" "ellipsis" ] [ text entry.name ]
            , div [ class "mono", style "font-size" "11px", style "color" "var(--fg-muted)", style "overflow" "hidden", style "text-overflow" "ellipsis" ] [ text entry.path ]
            ]
        , viewStatusBadge entry.gitStatus
        ]


viewStatusBadge : Maybe String -> Html msg
viewStatusBadge statusOpt =
    case statusOpt of
        Nothing ->
            text ""

        Just st ->
            let
                ( letter, cls ) =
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
            span [ class ("status-letter " ++ cls), title st ] [ text letter ]


viewEditorMain : Model -> Html Msg
viewEditorMain model =
    div [ class "main-column" ]
        (case model.activeBuffer of
            Nothing ->
                [ div [ class "empty-state" ]
                    [ h3 [] [ text "Select a file or image to inspect" ]
                    , p [] [ text "Pick any code file or image (PNG, JPG, SVG, WEBP, GIF, ICO) in the explorer on the left, or press Ctrl+P / Cmd+P to jump by name." ]
                    , button [ class "btn", onClick (ToggleQuickJump True) ] [ text "Quick Jump to File (Ctrl+P)" ]
                    ]
                ]

            Just buf ->
                let
                    showingImage =
                        buf.isImage && not buf.viewSvgSource && buf.imageDataUrl /= Nothing

                    diags =
                        Dict.get buf.path model.extDiagnostics |> Maybe.withDefault []
                in
                [ div [ class "main-header" ]
                    [ div [ style "display" "flex", style "align-items" "center", style "gap" "8px", style "min-width" "0", style "flex-wrap" "wrap" ]
                        [ if buf.dirty then
                            span [ class "dirty-dot", title "Unsaved changes" ] []

                          else
                            text ""
                        , span [ class "mono", style "font-weight" "600" ] [ text buf.path ]
                        , span [ class "badge" ]
                            [ text (Maybe.withDefault buf.language buf.imageMime) ]
                        , case buf.imageDimensions of
                            Just ( w, h ) ->
                                if buf.isImage then
                                    span [ class "badge badge-accent mono" ]
                                        [ text (String.fromInt w ++ " × " ++ String.fromInt h ++ " px") ]

                                else
                                    text ""

                            Nothing ->
                                text ""
                        , span [ style "font-size" "11.5px", style "color" "var(--fg-muted)" ]
                            [ text (formatBytes buf.sizeBytes) ]
                        ]
                    , div [ style "display" "flex", style "align-items" "center", style "gap" "6px", style "flex-wrap" "wrap" ]
                        (if showingImage then
                            viewImageToolbarControls buf

                         else
                            viewCodeToolbarControls model buf
                        )
                    ]
                , case buf.diskConflict of
                    Just _ ->
                        div [ class "banner banner-attention" ]
                            [ span []
                                [ strong [] [ text "Changed on disk: " ]
                                , text "This file was updated externally (for example by an agent) while you have unsaved edits."
                                ]
                            , div [ style "display" "flex", style "gap" "6px" ]
                                [ button [ class "btn btn-sm", onClick ReloadFromDiskConflict ]
                                    [ text "Reload from disk" ]
                                , button [ class "btn btn-sm btn-primary", onClick OverwriteDiskConflict ]
                                    [ text "Overwrite disk with my edits" ]
                                ]
                            ]

                    Nothing ->
                        text ""
                , if showingImage then
                    viewImageStage buf

                  else if not buf.editable then
                    div [ class "empty-state" ]
                        [ h3 [] [ text buf.name ]
                        , p [] [ text (Maybe.withDefault "This file cannot be edited as UTF-8 text." buf.uneditableReason) ]
                        , p [ class "mono" ] [ text ("Size: " ++ formatBytes buf.sizeBytes) ]
                        ]

                  else
                    div [ class "editor-wrapper" ]
                        [ node "atlas-editor"
                            [ property "docKey" (Encode.string (buf.path ++ "::" ++ String.fromInt buf.revision))
                            , property "initialValue" (Encode.string buf.currentContent)
                            , property "language" (Encode.string buf.language)
                            , property "gutterMarkers" (Decoders.encodeGutterMarkers buf.gutter)
                            , property "diagnostics" (Decoders.encodeDiagnostics diags)
                            , property "showMinimap" (Encode.bool model.showMinimap)
                            , property "jumpToLine" (Encode.int buf.jumpToLine)
                            , property "readOnly" (Encode.bool False)
                            , on "editor-change" decodeEditorChange
                            , on "editor-cursor" decodeEditorCursor
                            , on "editor-save" (Decode.succeed SaveActiveFile)
                            , on "editor-goto-def" decodeEditorGoToDef
                            ]
                            []
                        , viewEditorStatusBar buf diags
                        ]
                ]
        )


viewImageToolbarControls : EditorBuffer -> List (Html Msg)
viewImageToolbarControls buf =
    let
        currentZoom =
            if buf.imageZoom <= 0 then
                100

            else
                buf.imageZoom
    in
    [ button
        [ class
            ("btn btn-sm"
                ++ (if buf.imageZoom == 0 then
                        " btn-active"

                    else
                        ""
                   )
            )
        , onClick (SetImageZoom 0)
        ]
        [ text "Fit" ]
    , button
        [ class "btn btn-sm"
        , onClick (SetImageZoom (Basics.max 25 (currentZoom - 25)))
        ]
        [ text "−" ]
    , button
        [ class
            ("btn btn-sm mono"
                ++ (if buf.imageZoom == 100 then
                        " btn-active"

                    else
                        ""
                   )
            )
        , onClick (SetImageZoom 100)
        ]
        [ text
            (if buf.imageZoom == 0 then
                "100%"

             else
                String.fromInt buf.imageZoom ++ "%"
            )
        ]
    , button
        [ class "btn btn-sm"
        , onClick (SetImageZoom (Basics.min 500 (currentZoom + 25)))
        ]
        [ text "+" ]
    , select
        [ class "select"
        , style "padding" "3px 7px"
        , value buf.imageBackdrop
        , onInput SetImageBackdrop
        , title "Image backdrop"
        ]
        [ option [ value "checker" ] [ text "Bg: Checkerboard" ]
        , option [ value "dark" ] [ text "Bg: Dark" ]
        , option [ value "light" ] [ text "Bg: Light" ]
        ]
    , if buf.editable then
        button [ class "btn btn-sm", onClick ToggleSvgSourceView ]
            [ text "Edit SVG Source" ]

      else
        text ""
    ]


viewCodeToolbarControls : Model -> EditorBuffer -> List (Html Msg)
viewCodeToolbarControls model buf =
    [ if buf.isImage then
        button [ class "btn btn-sm", onClick ToggleSvgSourceView ]
            [ text "Preview SVG" ]

      else
        text ""
    , if String.startsWith ".spec/" buf.path && String.endsWith ".json" buf.path then
        button
            [ class "btn btn-sm"
            , onClick (JumpFromGitToSpec (specNodeIdFromPath buf.path) Nothing)
            ]
            [ text "Open in Spec" ]

      else
        text ""
    , if buf.editable then
        button
            [ class
                ("btn btn-sm"
                    ++ (if model.showMinimap then
                            " btn-active"

                        else
                            ""
                       )
                )
            , onClick ToggleEditorMinimap
            , title "Toggle right-hand file minimap"
            ]
            [ text "Minimap" ]

      else
        text ""
    , if buf.editable then
        button
            [ class "btn btn-sm"
            , onClick FormatActiveFile
            , title "Format document with active VS Code extension (Shift+Alt+F)"
            ]
            [ text "Format" ]

      else
        text ""
    , if buf.editable then
        button
            [ class
                ("btn btn-sm"
                    ++ (if buf.dirty then
                            " btn-primary"

                        else
                            ""
                       )
                )
            , disabled (not buf.dirty)
            , onClick SaveActiveFile
            ]
            [ text
                (if buf.dirty then
                    "Save (Ctrl+S)"

                 else
                    "Saved"
                )
            ]

      else
        text ""
    ]


viewImageStage : EditorBuffer -> Html Msg
viewImageStage buf =
    let
        dataUrl =
            Maybe.withDefault "" buf.imageDataUrl

        stageBgClass =
            case buf.imageBackdrop of
                "dark" ->
                    "image-stage bg-dark"

                "light" ->
                    "image-stage bg-light"

                _ ->
                    "image-stage bg-checker"

        zoomAttrs =
            if buf.imageZoom <= 0 then
                [ class "image-preview-el fit" ]

            else
                case buf.imageDimensions of
                    Just ( natW, _ ) ->
                        let
                            scaledW =
                                Basics.max 16 ((natW * buf.imageZoom) // 100)
                        in
                        [ class "image-preview-el"
                        , style "width" (String.fromInt scaledW ++ "px")
                        , style "height" "auto"
                        ]

                    Nothing ->
                        [ class "image-preview-el"
                        , style "transform" ("scale(" ++ String.fromFloat (toFloat buf.imageZoom / 100.0) ++ ")")
                        , style "transform-origin" "center center"
                        ]
    in
    div [ class "image-viewer-shell" ]
        [ div [ class stageBgClass ]
            [ img
                ([ src dataUrl
                 , alt buf.name
                 , on "load" decodeImageDimensions
                 ]
                    ++ zoomAttrs
                )
                []
            ]
        ]


decodeImageDimensions : Decode.Decoder Msg
decodeImageDimensions =
    Decode.field "target"
        (Decode.map2 ImageLoadedDimensions
            (Decode.field "naturalWidth" Decode.int)
            (Decode.field "naturalHeight" Decode.int)
        )


viewEditorStatusBar : EditorBuffer -> List EditorDiagnostic -> Html Msg
viewEditorStatusBar buf diags =
    let
        addedCount =
            List.length (List.filter (\g -> g.kind == "added") buf.gutter)

        modCount =
            List.length (List.filter (\g -> g.kind == "modified") buf.gutter)

        delCount =
            List.length (List.filter (\g -> g.kind == "deleted") buf.gutter)
    in
    div [ class "editor-statusbar" ]
        [ div [ style "display" "flex", style "gap" "12px" ]
            [ span [ class "mono" ]
                [ text ("Ln " ++ String.fromInt buf.cursorLine ++ ", Col " ++ String.fromInt buf.cursorCol) ]
            , if List.isEmpty buf.gutter then
                span [] [ text "Git: clean vs HEAD" ]

              else
                span [ class "mono" ]
                    [ text
                        ("Git gutter: +"
                            ++ String.fromInt addedCount
                            ++ " ~"
                            ++ String.fromInt modCount
                            ++ " -"
                            ++ String.fromInt delCount
                        )
                    ]
            , if List.isEmpty diags then
                text ""

              else
                span [ class "mono", style "color" "var(--attention)" ]
                    [ text ("Diagnostics: " ++ String.fromInt (List.length diags)) ]
            ]
        , div [ style "display" "flex", style "gap" "12px" ]
            [ span [] [ text "UTF-8" ]
            , span [] [ text buf.language ]
            ]
        ]


decodeEditorChange : Decode.Decoder Msg
decodeEditorChange =
    Decode.field "detail"
        (Decode.map3 (\v l c -> EditorChanged { value = v, line = l, col = c })
            (Decode.field "value" Decode.string)
            (Decode.field "line" Decode.int)
            (Decode.field "col" Decode.int)
        )


decodeEditorCursor : Decode.Decoder Msg
decodeEditorCursor =
    Decode.field "detail"
        (Decode.map2 (\l c -> EditorCursorMoved { line = l, col = c })
            (Decode.field "line" Decode.int)
            (Decode.field "col" Decode.int)
        )


decodeEditorGoToDef : Decode.Decoder Msg
decodeEditorGoToDef =
    Decode.field "detail"
        (Decode.map2 (\p l -> EditorGoToDefinition { path = p, line = l })
            (Decode.field "path" Decode.string)
            (Decode.field "line" Decode.int)
        )



-- QUICK JUMP (`Ctrl+P` / `Cmd+P`)
-- Spec: FIL-2


rankFiles : String -> List FlatFileEntry -> List FlatFileEntry
rankFiles rawQuery files =
    let
        q =
            String.toLower (String.trim rawQuery)
    in
    if q == "" then
        List.take 40 files

    else
        files
            |> List.filterMap
                (\entry ->
                    let
                        lowerName =
                            String.toLower entry.name

                        lowerPath =
                            String.toLower entry.path
                    in
                    if lowerName == q then
                        Just ( 0, entry )

                    else if String.startsWith q lowerName then
                        Just ( 1, entry )

                    else if String.contains q lowerName then
                        Just ( 2, entry )

                    else if String.contains q lowerPath then
                        Just ( 3, entry )

                    else
                        Nothing
                )
            |> List.sortBy (\( score, entry ) -> ( score, String.length entry.path, entry.path ))
            |> List.take 40
            |> List.map Tuple.second


viewQuickJumpModal : Model -> Html Msg
viewQuickJumpModal model =
    if not model.quickJumpOpen then
        text ""

    else
        let
            flat =
                model.fileTree |> Maybe.map .flatFiles |> Maybe.withDefault []

            matches =
                rankFiles model.quickJumpQuery flat
        in
        div [ class "modal-backdrop", onClick (ToggleQuickJump False) ]
            [ div
                [ class "modal-card"
                , Html.Events.stopPropagationOn "click" (Decode.succeed ( ToggleQuickJump True, True ))
                ]
                [ Html.form [ class "modal-header", onSubmit QuickJumpSubmit ]
                    [ input
                        [ class "input"
                        , style "flex" "1"
                        , placeholder "Jump to any file in workspace (Enter opens top match)…"
                        , value model.quickJumpQuery
                        , onInput UpdateQuickJumpQuery
                        , autofocus True
                        ]
                        []
                    , button [ class "btn btn-sm", type_ "button", onClick (ToggleQuickJump False) ] [ text "Esc" ]
                    ]
                , div [ class "modal-body" ]
                    (if List.isEmpty matches then
                        [ div [ style "padding" "18px", style "text-align" "center", style "color" "var(--fg-muted)" ]
                            [ text "No matching workspace files." ]
                        ]

                     else
                        List.indexedMap
                            (\idx entry ->
                                button
                                    [ class
                                        ("quick-row"
                                            ++ (if idx == 0 then
                                                    " active"

                                                else
                                                    ""
                                               )
                                        )
                                    , onClick (OpenFile entry.path 0)
                                    ]
                                    [ div []
                                        [ strong [] [ text entry.name ]
                                        , span [ class "mono", style "margin-left" "8px", style "color" "var(--fg-muted)" ]
                                            [ text entry.path ]
                                        ]
                                    , viewStatusBadge entry.gitStatus
                                    ]
                            )
                            matches
                    )
                ]
            ]


specNodeIdFromPath : String -> String
specNodeIdFromPath path =
    let
        withoutPrefix =
            if String.startsWith ".spec/" path then
                String.dropLeft 6 path

            else
                path

        withoutExt =
            if String.endsWith ".json" withoutPrefix then
                String.dropRight 5 withoutPrefix

            else
                withoutPrefix
    in
    if withoutExt == "index" then
        ""

    else if String.endsWith "/index" withoutExt then
        String.dropRight 6 withoutExt

    else
        withoutExt


formatBytes : Int -> String
formatBytes n =
    if n < 1024 then
        String.fromInt n ++ " B"

    else if n < 1048576 then
        String.fromInt (n // 1024) ++ " KB"

    else
        String.fromInt (n // 1048576) ++ " MB"
