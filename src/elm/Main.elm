module Main exposing (main)

-- Atlas Elm root application: workspace shell, primary navigation rail,
-- keyboard shortcuts, live watcher updates, CLI agent sessions, VS Code
-- extensions & Command Palette, built-in terminal dock, and surface coordination.
-- Spec: APP-1, APP-2, APP-3, APP-4, APP-5, FIL-7, FIL-8, FIL-10, FIL-11, GIT-1, charter.RWK-2, charter.RWK-3, charter.RWK-6, AGT-1, AGT-3, AGT-4, AGT-5, AGT-6, EXT-1, EXT-2, EXT-3, EXT-4, EXT-5, TRM-1, TRM-2, TRM-3, ENG-1, ENG-2, DEV-4

import Browser
import Decoders
import Dict
import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Events exposing (onClick, onInput, onSubmit)
import Json.Decode as Decode
import Json.Encode as Encode
import Ports
import Set
import Types exposing (..)
import View.AgentsView as AgentsView
import View.ExtensionsView as ExtensionsView
import View.FilesView as FilesView
import View.GitView as GitView
import View.SpecView as SpecView
import View.TerminalDock as TerminalDock


main : Program Flags Model Msg
main =
    Browser.element
        { init = init
        , update = update
        , subscriptions = subscriptions
        , view = view
        }


init : Flags -> ( Model, Cmd Msg )
init flags =
    ( { isTauri = flags.isTauri
      , isDev = flags.isDev
      , surface = GitSurface
      , workspace = Nothing
      , recentWorkspaces = []
      , theme = "system"
      , workspaceModalOpen = False
      , workspacePathInput = ""
      , directoryListing = Nothing
      , quickJumpOpen = False
      , quickJumpQuery = ""
      , errorBanner = Nothing
      , toast = Nothing
      , fileTree = Nothing
      , includeIgnored = False
      , fileFilter = ""
      , expandedDirs = Set.fromList [ ".spec", "src", "src/elm", "src-tauri", "src-tauri/src" ]
      , newFileOpen = False
      , newFilePathInput = ""
      , activeBuffer = Nothing
      , showMinimap = True
      , pendingCheckOnDiskChange = False
      , pendingJumpLine = 0
      , gitOverview = Nothing
      , gitMode = "working"
      , gitTarget = ""
      , selectedGitFile = Nothing
      , selectedGitDiff = Nothing
      , gitShowSpecOverview = False
      , gitRawSpecJson = False
      , diffLayout = UnifiedDiff
      , gitSpecFilter = DiffFilterAll
      , expandedUnchangedReqs = Set.empty
      , lastWatchPulse = Nothing
      , loadedSpec = Nothing
      , specSource = "working"
      , specSubView = SpecBrowseView
      , specOutlineOpen = True
      , selectedSpecNode = ""
      , highlightedEntryId = Nothing
      , specSearchQuery = ""
      , specFindTab = FindAll
      , expandedHistories = Set.empty
      , showDeprecatedEntries = False
      , specCompareBase = "HEAD"
      , specCompareTarget = "working"
      , specComparison = Nothing
      , specCompareFilter = DiffFilterAll
      , specLightbox = Nothing
      , reworkForm = NoReworkForm
      , agentClis = []
      , ptySessions = []
      , selectedAgentId = Nothing
      , newAgentOpen = False
      , newAgentCliId = "agy"
      , newAgentCommand = "agy"
      , newAgentTitle = ""
      , newAgentUseWorktree = False
      , newAgentWorktreeBranch = ""
      , newAgentInitialPrompt = ""
      , agentQuickPrompt = ""
      , terminalDockOpen = False
      , activeTerminalId = Nothing
      , extensionsSnapshot = Nothing
      , extensionsTab = InstalledExtensionsTab
      , selectedExtensionId = Nothing
      , marketplaceQuery = ""
      , marketplaceResults = []
      , marketplaceLoading = False
      , vsixInstallOpen = False
      , vsixPathInput = ""
      , extDiagnostics = Dict.empty
      , extStatusBar = []
      , extOutputLines = []
      , extOutputOpen = False
      , extWebview = Nothing
      , commandPaletteOpen = False
      , commandPaletteQuery = ""
      }
    , Cmd.batch
        [ Ports.sendCmd "get_bootstrap" []
        , Ports.sendCmd "list_agent_clis" []
        , cmdListExtensions Nothing
        ]
    )


subscriptions : Model -> Sub Msg
subscriptions _ =
    Ports.fromBackend InboundPort



-- UPDATE


update : Msg -> Model -> ( Model, Cmd Msg )
update msg model =
    case msg of
        InboundPort rawVal ->
            handleInbound rawVal model

        SwitchSurface nextSurface ->
            ( { model | surface = nextSurface }, Cmd.none )

        SetTheme nextTheme ->
            ( { model | theme = nextTheme }
            , Ports.sendCmd "set_theme" [ ( "theme", Encode.string nextTheme ) ]
            )

        DismissError ->
            ( { model | errorBanner = Nothing }, Cmd.none )

        DismissToast ->
            ( { model | toast = Nothing }, Cmd.none )

        ToggleWorkspaceModal open ->
            let
                browseCmd =
                    if open && model.directoryListing == Nothing then
                        cmdBrowseDirectories Nothing

                    else
                        Cmd.none
            in
            ( { model
                | workspaceModalOpen = open
                , workspacePathInput =
                    if open then
                        model.workspace |> Maybe.map .path |> Maybe.withDefault ""

                    else
                        model.workspacePathInput
              }
            , browseCmd
            )

        BrowseDirectory pathOpt ->
            ( model, cmdBrowseDirectories pathOpt )

        UpdateWorkspaceInput val ->
            ( { model | workspacePathInput = val }, Cmd.none )

        SubmitOpenWorkspace path ->
            let
                trimmed =
                    String.trim path
            in
            if trimmed == "" then
                ( model, Cmd.none )

            else
                ( { model
                    | workspaceModalOpen = False
                    , activeBuffer = Nothing
                    , selectedGitFile = Nothing
                    , selectedGitDiff = Nothing
                    , selectedSpecNode = ""
                    , specComparison = Nothing
                    , reworkForm = NoReworkForm
                  }
                , Ports.sendCmd "open_workspace" [ ( "path", Encode.string trimmed ) ]
                )

        ToggleQuickJump open ->
            ( { model
                | quickJumpOpen = open
                , quickJumpQuery =
                    if open then
                        ""

                    else
                        model.quickJumpQuery
              }
            , Cmd.none
            )

        UpdateQuickJumpQuery q ->
            ( { model | quickJumpQuery = q }, Cmd.none )

        QuickJumpSubmit ->
            let
                flat =
                    model.fileTree |> Maybe.map .flatFiles |> Maybe.withDefault []
            in
            case List.head (FilesView.rankFiles model.quickJumpQuery flat) of
                Just top ->
                    openFileCmd { model | quickJumpOpen = False, surface = FilesSurface } top.path 0

                Nothing ->
                    ( model, Cmd.none )

        RefreshWorkspace ->
            ( model, refreshAllForWorkspace model )

        ToggleFolder dirPath ->
            let
                nextSet =
                    if Set.member dirPath model.expandedDirs then
                        Set.remove dirPath model.expandedDirs

                    else
                        Set.insert dirPath model.expandedDirs
            in
            ( { model | expandedDirs = nextSet }, Cmd.none )

        ToggleIncludeIgnored ->
            let
                nextVal =
                    not model.includeIgnored
            in
            ( { model | includeIgnored = nextVal }
            , case model.workspace of
                Just ws ->
                    cmdListFiles ws.path nextVal

                Nothing ->
                    Cmd.none
            )

        UpdateFileFilter val ->
            ( { model | fileFilter = val }, Cmd.none )

        SubmitFileFilter ->
            let
                flat =
                    model.fileTree |> Maybe.map .flatFiles |> Maybe.withDefault []
            in
            case List.head (FilesView.rankFiles model.fileFilter flat) of
                Just top ->
                    openFileCmd model top.path 0

                Nothing ->
                    ( model, Cmd.none )

        OpenFile path jumpLine ->
            openFileCmd { model | quickJumpOpen = False, surface = FilesSurface, specLightbox = Nothing } path jumpLine

        ToggleNewFileForm open ->
            ( { model | newFileOpen = open, newFilePathInput = "" }, Cmd.none )

        UpdateNewFilePath val ->
            ( { model | newFilePathInput = val }, Cmd.none )

        SubmitCreateFile ->
            case ( model.workspace, String.trim model.newFilePathInput ) of
                ( Just ws, relPath ) ->
                    if relPath == "" then
                        ( model, Cmd.none )

                    else
                        ( { model | newFileOpen = False, newFilePathInput = "" }
                        , Ports.sendCmd "create_file"
                            [ ( "workspace", Encode.string ws.path )
                            , ( "path", Encode.string relPath )
                            ]
                        )

                _ ->
                    ( model, Cmd.none )

        EditorChanged detail ->
            case model.activeBuffer of
                Nothing ->
                    ( model, Cmd.none )

                Just buf ->
                    let
                        nextBuf =
                            { buf
                                | currentContent = detail.value
                                , dirty = detail.value /= buf.savedContent
                                , cursorLine = detail.line
                                , cursorCol = detail.col
                            }
                    in
                    ( { model | activeBuffer = Just nextBuf }, Cmd.none )

        EditorCursorMoved detail ->
            case model.activeBuffer of
                Nothing ->
                    ( model, Cmd.none )

                Just buf ->
                    ( { model | activeBuffer = Just { buf | cursorLine = detail.line, cursorCol = detail.col } }
                    , Cmd.none
                    )

        SaveActiveFile ->
            case ( model.workspace, model.activeBuffer ) of
                ( Just ws, Just buf ) ->
                    if buf.editable && buf.dirty then
                        ( model
                        , Ports.sendCmd "write_file"
                            [ ( "workspace", Encode.string ws.path )
                            , ( "path", Encode.string buf.path )
                            , ( "content", Encode.string buf.currentContent )
                            ]
                        )

                    else
                        ( model, Cmd.none )

                _ ->
                    ( model, Cmd.none )

        ReloadFromDiskConflict ->
            case model.activeBuffer of
                Just buf ->
                    case buf.diskConflict of
                        Just fresh ->
                            ( { model
                                | activeBuffer =
                                    Just
                                        { buf
                                            | savedContent = fresh.content
                                            , currentContent = fresh.content
                                            , dirty = False
                                            , diskVersion = fresh.diskVersion
                                            , diskConflict = Nothing
                                            , gutter = fresh.gutter
                                            , sizeBytes = fresh.sizeBytes
                                            , revision = buf.revision + 1
                                        }
                              }
                            , Cmd.none
                            )

                        Nothing ->
                            ( model, Cmd.none )

                Nothing ->
                    ( model, Cmd.none )

        OverwriteDiskConflict ->
            case ( model.workspace, model.activeBuffer ) of
                ( Just ws, Just buf ) ->
                    ( { model | activeBuffer = Just { buf | diskConflict = Nothing } }
                    , Ports.sendCmd "write_file"
                        [ ( "workspace", Encode.string ws.path )
                        , ( "path", Encode.string buf.path )
                        , ( "content", Encode.string buf.currentContent )
                        ]
                    )

                _ ->
                    ( model, Cmd.none )

        ToggleEditorMinimap ->
            ( { model | showMinimap = not model.showMinimap }, Cmd.none )

        FormatActiveFile ->
            case model.activeBuffer of
                Just buf ->
                    if buf.editable then
                        ( model
                        , Ports.sendCmd "format_active_editor"
                            [ ( "path", Encode.string buf.path ) ]
                        )

                    else
                        ( model, Cmd.none )

                Nothing ->
                    ( model, Cmd.none )

        EditorGoToDefinition loc ->
            openFileCmd { model | surface = FilesSurface } loc.path loc.line

        SetImageZoom zoom ->
            case model.activeBuffer of
                Just buf ->
                    ( { model | activeBuffer = Just { buf | imageZoom = zoom } }, Cmd.none )

                Nothing ->
                    ( model, Cmd.none )

        SetImageBackdrop bg ->
            case model.activeBuffer of
                Just buf ->
                    ( { model | activeBuffer = Just { buf | imageBackdrop = bg } }, Cmd.none )

                Nothing ->
                    ( model, Cmd.none )

        ImageLoadedDimensions w h ->
            case model.activeBuffer of
                Just buf ->
                    ( { model | activeBuffer = Just { buf | imageDimensions = Just ( w, h ) } }, Cmd.none )

                Nothing ->
                    ( model, Cmd.none )

        ToggleSvgSourceView ->
            case model.activeBuffer of
                Just buf ->
                    ( { model | activeBuffer = Just { buf | viewSvgSource = not buf.viewSvgSource } }, Cmd.none )

                Nothing ->
                    ( model, Cmd.none )

        SetGitMode mode target ->
            let
                nextModel =
                    { model
                        | gitMode = mode
                        , gitTarget = target
                        , selectedGitFile = Nothing
                        , selectedGitDiff = Nothing
                        , gitShowSpecOverview = False
                    }
            in
            ( nextModel
            , case model.workspace of
                Just ws ->
                    cmdGitOverview ws.path mode target

                Nothing ->
                    Cmd.none
            )

        SelectGitBranchTarget branch ->
            if branch == "" then
                update (SetGitMode "working" "") model

            else
                update (SetGitMode "branch" branch) model

        SelectGitCommit commitHash ->
            if model.gitMode == "commit" && model.gitTarget == commitHash then
                update (SetGitMode "working" "") model

            else
                update (SetGitMode "commit" commitHash) model

        SelectGitFile path ->
            ( { model | selectedGitFile = Just path, gitShowSpecOverview = False, gitRawSpecJson = False }
            , case model.workspace of
                Just ws ->
                    cmdGitFileDiff ws.path model.gitMode model.gitTarget path

                Nothing ->
                    Cmd.none
            )

        SelectGitSpecOverview ->
            ( { model | gitShowSpecOverview = True }, Cmd.none )

        ToggleGitRawSpecJson ->
            ( { model | gitRawSpecJson = not model.gitRawSpecJson }, Cmd.none )

        SetDiffLayout layout ->
            ( { model | diffLayout = layout }, Cmd.none )

        SetGitSpecFilter filt ->
            ( { model | gitSpecFilter = filt }, Cmd.none )

        ToggleUnchangedReqs itemId ->
            let
                next =
                    if Set.member itemId model.expandedUnchangedReqs then
                        Set.remove itemId model.expandedUnchangedReqs

                    else
                        Set.insert itemId model.expandedUnchangedReqs
            in
            ( { model | expandedUnchangedReqs = next }, Cmd.none )

        JumpFromGitToEditor path line ->
            openFileCmd { model | surface = FilesSurface } path line

        JumpFromGitToSpec nodeId entryOpt ->
            ( { model
                | surface = SpecSurface
                , specSubView = SpecBrowseView
                , selectedSpecNode = nodeId
                , highlightedEntryId = entryOpt
              }
            , Cmd.none
            )

        SetSpecSource src ->
            ( { model | specSource = src, reworkForm = NoReworkForm, specLightbox = Nothing }
            , case model.workspace of
                Just ws ->
                    cmdLoadSpec ws.path src

                Nothing ->
                    Cmd.none
            )

        SetSpecSubView sub ->
            let
                cmd =
                    case ( sub, model.workspace ) of
                        ( SpecCompareView, Just ws ) ->
                            cmdCompareSpecs ws.path model.specCompareBase model.specCompareTarget

                        _ ->
                            Cmd.none
            in
            ( { model | specSubView = sub }, cmd )

        ToggleSpecOutline ->
            ( { model | specOutlineOpen = not model.specOutlineOpen }, Cmd.none )

        SelectSpecNode nodeId entryOpt ->
            ( { model
                | specSubView = SpecBrowseView
                , selectedSpecNode = nodeId
                , highlightedEntryId = entryOpt
                , reworkForm = NoReworkForm
                , specLightbox = Nothing
              }
            , Cmd.none
            )

        UpdateSpecSearch q ->
            ( { model | specSearchQuery = q }, Cmd.none )

        SubmitSpecSearch ->
            case model.loadedSpec of
                Nothing ->
                    ( model, Cmd.none )

                Just spec ->
                    case List.head (SpecView.findSpecEntries spec model.specSearchQuery model.specFindTab) of
                        Just top ->
                            ( { model
                                | selectedSpecNode = top.nodeId
                                , highlightedEntryId =
                                    if top.kind == "part" then
                                        Nothing

                                    else
                                        Just top.id
                              }
                            , Cmd.none
                            )

                        Nothing ->
                            ( model, Cmd.none )

        SetSpecFindTab tab ->
            ( { model | specFindTab = tab }, Cmd.none )

        ToggleRequirementHistory reqId ->
            let
                next =
                    if Set.member reqId model.expandedHistories then
                        Set.remove reqId model.expandedHistories

                    else
                        Set.insert reqId model.expandedHistories
            in
            ( { model | expandedHistories = next }, Cmd.none )

        ToggleDeprecatedSection ->
            ( { model | showDeprecatedEntries = not model.showDeprecatedEntries }, Cmd.none )

        SetSpecCompareBase base ->
            ( { model | specCompareBase = base }, Cmd.none )

        SetSpecCompareTarget target ->
            ( { model | specCompareTarget = target }, Cmd.none )

        RunSpecComparison ->
            ( model
            , case model.workspace of
                Just ws ->
                    cmdCompareSpecs ws.path model.specCompareBase model.specCompareTarget

                Nothing ->
                    Cmd.none
            )

        SetSpecCompareFilter filt ->
            ( { model | specCompareFilter = filt }, Cmd.none )

        OpenSpecLightbox fig gallery ->
            let
                effectiveGallery =
                    if List.isEmpty gallery then
                        [ fig ]

                    else
                        gallery
            in
            ( { model | specLightbox = Just { figure = fig, gallery = effectiveGallery, zoom = 0 } }, Cmd.none )

        CloseSpecLightbox ->
            ( { model | specLightbox = Nothing }, Cmd.none )

        StepSpecLightbox delta ->
            case model.specLightbox of
                Nothing ->
                    ( model, Cmd.none )

                Just lb ->
                    let
                        total =
                            List.length lb.gallery
                    in
                    if total <= 1 then
                        ( model, Cmd.none )

                    else
                        let
                            curIdx =
                                lb.gallery
                                    |> List.indexedMap Tuple.pair
                                    |> List.filter (\( _, g ) -> g.src == lb.figure.src && g.id == lb.figure.id)
                                    |> List.head
                                    |> Maybe.map Tuple.first
                                    |> Maybe.withDefault 0

                            nextIdx =
                                modBy total (curIdx + delta + total)

                            nextFig =
                                lb.gallery
                                    |> List.drop nextIdx
                                    |> List.head
                                    |> Maybe.withDefault lb.figure
                        in
                        ( { model | specLightbox = Just { lb | figure = nextFig } }, Cmd.none )

        SetSpecLightboxZoom z ->
            case model.specLightbox of
                Nothing ->
                    ( model, Cmd.none )

                Just lb ->
                    ( { model | specLightbox = Just { lb | zoom = Basics.max 0 (Basics.min 400 z) } }, Cmd.none )

        ToggleReworkMode active ->
            ( { model | reworkForm = NoReworkForm }
            , case model.workspace of
                Just ws ->
                    Ports.sendCmd "set_rework_active"
                        [ ( "workspace", Encode.string ws.path )
                        , ( "active", Encode.bool active )
                        ]

                Nothing ->
                    Cmd.none
            )

        RevertReworkItem itemId ->
            ( { model | reworkForm = NoReworkForm }
            , case model.workspace of
                Just ws ->
                    Ports.sendCmd "revert_rework_item"
                        [ ( "workspace", Encode.string ws.path )
                        , ( "itemId", Encode.string itemId )
                        ]

                Nothing ->
                    Cmd.none
            )

        DiscardAllRework ->
            ( { model | reworkForm = NoReworkForm }
            , case model.workspace of
                Just ws ->
                    Ports.sendCmd "discard_rework" [ ( "workspace", Encode.string ws.path ) ]

                Nothing ->
                    Cmd.none
            )

        OpenEditPartForm itemId item ->
            ( { model
                | reworkForm =
                    EditPartForm
                        { itemId = itemId
                        , title = item.title
                        , summary = Maybe.withDefault "" item.summary
                        , layout = Maybe.withDefault "document" item.layout
                        , description = Maybe.withDefault "" item.description
                        , deprecated = item.deprecation /= Nothing
                        , deprecationReason = item.deprecation |> Maybe.map .reason |> Maybe.withDefault ""
                        , dependsOnText = String.join ", " item.dependsOn
                        , relatedText = String.join ", " item.related
                        }
              }
            , Cmd.none
            )

        OpenAddPartForm parentId ->
            ( { model
                | reworkForm =
                    AddPartForm
                        { parentId = parentId
                        , slug = ""
                        , title = ""
                        , summary = ""
                        , layout = "document"
                        , description = ""
                        }
              }
            , Cmd.none
            )

        OpenAddRequirementForm itemId ->
            let
                suggested =
                    model.loadedSpec
                        |> Maybe.map (\sp -> SpecView.suggestRequirementId sp itemId)
                        |> Maybe.withDefault "REQ-1"
            in
            ( { model
                | reworkForm =
                    AddRequirementForm
                        { itemId = itemId
                        , reqId = suggested
                        , text = ""
                        , level = "must"
                        , dependsOnText = ""
                        }
              }
            , Cmd.none
            )

        OpenReviseRequirementForm itemId req ->
            ( { model
                | reworkForm =
                    ReviseRequirementForm
                        { itemId = itemId
                        , original = req
                        , text = req.text
                        , level = Maybe.withDefault "must" req.level
                        , meaningChanged = True
                        , reason = ""
                        , dependsOnText = String.join ", " req.dependsOn
                        , relatedText = String.join ", " req.related
                        }
              }
            , Cmd.none
            )

        OpenDeprecateRequirementForm itemId req ->
            ( { model
                | reworkForm =
                    DeprecateRequirementForm
                        { itemId = itemId
                        , original = req
                        , reason = ""
                        , replacedByText = ""
                        }
              }
            , Cmd.none
            )

        OpenAddStoryForm itemId ->
            let
                suggested =
                    model.loadedSpec
                        |> Maybe.map SpecView.suggestStoryId
                        |> Maybe.withDefault "US-1"
            in
            ( { model
                | reworkForm =
                    AddStoryForm
                        { itemId = itemId
                        , storyId = suggested
                        , isDirectIntent = False
                        , directText = ""
                        , asWho = ""
                        , want = ""
                        , soThat = ""
                        , requirementsText = ""
                        , relatedText = ""
                        }
              }
            , Cmd.none
            )

        OpenReviseStoryForm itemId st ->
            ( { model
                | reworkForm =
                    ReviseStoryForm
                        { itemId = itemId
                        , original = st
                        , isDirectIntent = st.text /= Nothing
                        , directText = Maybe.withDefault "" st.text
                        , asWho = Maybe.withDefault "" st.asWho
                        , want = Maybe.withDefault "" st.want
                        , soThat = Maybe.withDefault "" st.soThat
                        , requirementsText = String.join ", " st.requirements
                        , relatedText = String.join ", " st.related
                        }
              }
            , Cmd.none
            )

        OpenDeprecateStoryForm itemId st ->
            ( { model
                | reworkForm =
                    DeprecateStoryForm
                        { itemId = itemId
                        , original = st
                        , reason = ""
                        }
              }
            , Cmd.none
            )

        OpenAddValueForm itemId ->
            ( { model
                | reworkForm =
                    AddValueForm
                        { itemId = itemId
                        , valId = ""
                        , valueType = "text"
                        , valueText = ""
                        , dark = ""
                        , unit = ""
                        , description = ""
                        }
              }
            , Cmd.none
            )

        OpenReviseValueForm itemId val ->
            ( { model
                | reworkForm =
                    ReviseValueForm
                        { itemId = itemId
                        , original = val
                        , valueText = val.displayValue
                        , dark = Maybe.withDefault "" val.dark
                        , unit = Maybe.withDefault "" val.unit
                        , description = Maybe.withDefault "" val.description
                        , reason = ""
                        }
              }
            , Cmd.none
            )

        OpenDeprecateValueForm itemId val ->
            ( { model
                | reworkForm =
                    DeprecateValueForm
                        { itemId = itemId
                        , original = val
                        , reason = ""
                        }
              }
            , Cmd.none
            )

        OpenAddFigureForm itemId ->
            ( { model
                | reworkForm =
                    AddFigureForm
                        { itemId = itemId
                        , figId = ""
                        , src = ""
                        , alt = ""
                        , caption = ""
                        , dependsOnText = ""
                        , relatedText = ""
                        }
              }
            , Cmd.none
            )

        OpenReviseFigureForm itemId fig ->
            ( { model
                | reworkForm =
                    ReviseFigureForm
                        { itemId = itemId
                        , originalSrc = fig.src
                        , original = fig
                        , figId = Maybe.withDefault "" fig.id
                        , src = fig.src
                        , alt = Maybe.withDefault "" fig.alt
                        , caption = Maybe.withDefault "" fig.caption
                        , dependsOnText = String.join ", " fig.dependsOn
                        , relatedText = String.join ", " fig.related
                        }
              }
            , Cmd.none
            )

        OpenDeprecateFigureForm itemId fig ->
            ( { model
                | reworkForm =
                    DeprecateFigureForm
                        { itemId = itemId
                        , originalSrc = fig.src
                        , original = fig
                        , reason = ""
                        , replacedByText = ""
                        }
              }
            , Cmd.none
            )

        UpdateReworkForm form ->
            ( { model | reworkForm = form }, Cmd.none )

        CancelReworkForm ->
            ( { model | reworkForm = NoReworkForm }, Cmd.none )

        SubmitReworkForm ->
            submitReworkForm model

        OpenReworkReviewModal ->
            ( { model | reworkForm = ReviewReworkModal { note = "", review = Nothing, loading = True } }
            , case model.workspace of
                Just ws ->
                    Ports.sendCmd "review_rework"
                        [ ( "workspace", Encode.string ws.path )
                        , ( "note", Encode.string "" )
                        ]

                Nothing ->
                    Cmd.none
            )

        UpdateReworkReviewNote note ->
            case model.reworkForm of
                ReviewReworkModal st ->
                    ( { model | reworkForm = ReviewReworkModal { st | note = note } }, Cmd.none )

                _ ->
                    ( model, Cmd.none )

        RefreshReworkReview ->
            case ( model.workspace, model.reworkForm ) of
                ( Just ws, ReviewReworkModal st ) ->
                    ( { model | reworkForm = ReviewReworkModal { st | loading = True } }
                    , Ports.sendCmd "review_rework"
                        [ ( "workspace", Encode.string ws.path )
                        , ( "note", Encode.string st.note )
                        ]
                    )

                _ ->
                    ( model, Cmd.none )

        ApplyReworkToDisk ->
            case model.workspace of
                Just ws ->
                    ( { model | reworkForm = NoReworkForm }
                    , Ports.sendCmd "apply_rework_to_disk"
                        [ ( "workspace", Encode.string ws.path ) ]
                    )

                Nothing ->
                    ( model, Cmd.none )

        ToggleTerminalDock ->
            let
                nextOpen =
                    not model.terminalDockOpen

                hasShell =
                    List.any (\s -> s.kind == "terminal") model.ptySessions

                spawnIfEmptyCmd =
                    case ( nextOpen && not hasShell, model.workspace ) of
                        ( True, Just ws ) ->
                            cmdSpawnShell ws.path

                        _ ->
                            Cmd.none
            in
            ( { model | terminalDockOpen = nextOpen }, spawnIfEmptyCmd )

        SpawnShellTab ->
            case model.workspace of
                Just ws ->
                    ( { model | terminalDockOpen = True }, cmdSpawnShell ws.path )

                Nothing ->
                    ( model, Cmd.none )

        SelectTerminalTab sid ->
            ( { model | activeTerminalId = Just sid }, Cmd.none )

        ClearTerminal sid ->
            ( model
            , Ports.sendCmd "clear_terminal_dom" [ ( "sessionId", Encode.string sid ) ]
            )

        StopPtySession sid ->
            ( model
            , Ports.sendCmd "pty_stop" [ ( "sessionId", Encode.string sid ) ]
            )

        ClosePtySession sid ->
            let
                remaining =
                    List.filter (\s -> s.id /= sid) model.ptySessions

                nextAgent =
                    if model.selectedAgentId == Just sid then
                        remaining
                            |> List.filter (\s -> s.kind == "agent")
                            |> List.head
                            |> Maybe.map .id

                    else
                        model.selectedAgentId

                nextTerm =
                    if model.activeTerminalId == Just sid then
                        remaining
                            |> List.filter (\s -> s.kind == "terminal")
                            |> List.head
                            |> Maybe.map .id

                    else
                        model.activeTerminalId
            in
            ( { model
                | ptySessions = remaining
                , selectedAgentId = nextAgent
                , activeTerminalId = nextTerm
              }
            , Ports.sendCmd "pty_close" [ ( "sessionId", Encode.string sid ) ]
            )

        RestartAgentSession prev ->
            let
                closeOld =
                    Ports.sendCmd "pty_close" [ ( "sessionId", Encode.string prev.id ) ]

                spawnNew =
                    Ports.sendCmd "spawn_agent_session"
                        [ ( "request"
                          , Encode.object
                                [ ( "workspace", Encode.string prev.workspace )
                                , ( "title", Encode.string prev.title )
                                , ( "cliId", Encode.string prev.cliId )
                                , ( "command", Encode.string prev.command )
                                , ( "useWorktree", Encode.bool (prev.worktreeBranch /= Nothing) )
                                , ( "worktreeBranch", Encode.string (Maybe.withDefault "" prev.worktreeBranch) )
                                , ( "initialPrompt", Encode.null )
                                , ( "rows", Encode.int 30 )
                                , ( "cols", Encode.int 110 )
                                ]
                          )
                        ]
            in
            ( { model | ptySessions = List.filter (\s -> s.id /= prev.id) model.ptySessions }
            , Cmd.batch [ closeOld, spawnNew ]
            )

        SelectAgentSession sid ->
            ( { model | selectedAgentId = Just sid, newAgentOpen = False, surface = AgentsSurface }, Cmd.none )

        ToggleNewAgentForm open ->
            ( { model | newAgentOpen = open }, Cmd.none )

        SelectNewAgentCli cliId ->
            let
                presetCmd =
                    model.agentClis
                        |> List.filter (\p -> p.id == cliId)
                        |> List.head
                        |> Maybe.map .command
                        |> Maybe.withDefault ""
            in
            ( { model
                | newAgentCliId = cliId
                , newAgentCommand = presetCmd
              }
            , Cmd.none
            )

        UpdateNewAgentCommand val ->
            ( { model | newAgentCommand = val }, Cmd.none )

        UpdateNewAgentTitle val ->
            ( { model | newAgentTitle = val }, Cmd.none )

        ToggleNewAgentWorktree enabled ->
            ( { model
                | newAgentUseWorktree = enabled
                , newAgentWorktreeBranch =
                    if enabled && String.trim model.newAgentWorktreeBranch == "" then
                        "agent/task-1"

                    else
                        model.newAgentWorktreeBranch
              }
            , Cmd.none
            )

        UpdateNewAgentWorktreeBranch val ->
            ( { model | newAgentWorktreeBranch = val }, Cmd.none )

        UpdateNewAgentInitialPrompt val ->
            ( { model | newAgentInitialPrompt = val }, Cmd.none )

        SubmitSpawnAgent ->
            case model.workspace of
                Nothing ->
                    ( model, Cmd.none )

                Just ws ->
                    let
                        cmdStr =
                            String.trim model.newAgentCommand
                    in
                    if cmdStr == "" then
                        ( model, Cmd.none )

                    else
                        let
                            initPromptVal =
                                if String.trim model.newAgentInitialPrompt == "" then
                                    Encode.null

                                else
                                    Encode.string model.newAgentInitialPrompt
                        in
                        ( { model
                            | newAgentOpen = False
                            , newAgentTitle = ""
                            , newAgentInitialPrompt = ""
                            , surface = AgentsSurface
                          }
                        , Ports.sendCmd "spawn_agent_session"
                            [ ( "request"
                              , Encode.object
                                    [ ( "workspace", Encode.string ws.path )
                                    , ( "title", Encode.string model.newAgentTitle )
                                    , ( "cliId", Encode.string model.newAgentCliId )
                                    , ( "command", Encode.string cmdStr )
                                    , ( "useWorktree", Encode.bool model.newAgentUseWorktree )
                                    , ( "worktreeBranch", Encode.string model.newAgentWorktreeBranch )
                                    , ( "initialPrompt", initPromptVal )
                                    , ( "rows", Encode.int 30 )
                                    , ( "cols", Encode.int 110 )
                                    ]
                              )
                            ]
                        )

        UpdateAgentQuickPrompt val ->
            ( { model | agentQuickPrompt = val }, Cmd.none )

        SubmitAgentQuickPrompt sid ->
            let
                promptText =
                    String.trim model.agentQuickPrompt
            in
            if promptText == "" then
                ( model, Cmd.none )

            else
                ( { model | agentQuickPrompt = "" }
                , Ports.sendCmd "pty_send_prompt"
                    [ ( "sessionId", Encode.string sid )
                    , ( "prompt", Encode.string promptText )
                    , ( "submit", Encode.bool True )
                    ]
                )

        RequestSpecAgentTask kind ->
            case model.workspace of
                Just ws ->
                    ( { model | toast = Just "Preparing standalone .spec briefing from madsbuch/specs…" }
                    , Ports.sendCmd "prepare_spec_task"
                        [ ( "workspace", Encode.string ws.path )
                        , ( "source", Encode.string model.specSource )
                        , ( "kind", Encode.string kind )
                        ]
                    )

                Nothing ->
                    ( model, Cmd.none )

        DispatchTaskToAgent titleHint promptText ->
            case findActiveRunningAgent model of
                Just sess ->
                    ( { model
                        | reworkForm = NoReworkForm
                        , surface = AgentsSurface
                        , selectedAgentId = Just sess.id
                        , toast = Just ("Sent task to " ++ sess.title)
                      }
                    , Ports.sendCmd "pty_send_prompt"
                        [ ( "sessionId", Encode.string sess.id )
                        , ( "prompt", Encode.string promptText )
                        , ( "submit", Encode.bool True )
                        ]
                    )

                Nothing ->
                    update (PrepareNewAgentWithPrompt titleHint promptText) model

        SendPromptToActiveAgent promptText ->
            case findActiveRunningAgent model of
                Just sess ->
                    ( { model
                        | reworkForm = NoReworkForm
                        , surface = AgentsSurface
                        , selectedAgentId = Just sess.id
                        , toast = Just ("Sent handover to " ++ sess.title)
                      }
                    , Ports.sendCmd "pty_send_prompt"
                        [ ( "sessionId", Encode.string sess.id )
                        , ( "prompt", Encode.string promptText )
                        , ( "submit", Encode.bool True )
                        ]
                    )

                Nothing ->
                    update (PrepareNewAgentWithPrompt "Spec rework" promptText) model

        PrepareNewAgentWithPrompt titleHint promptText ->
            ( { model
                | reworkForm = NoReworkForm
                , surface = AgentsSurface
                , newAgentOpen = True
                , newAgentTitle = titleHint
                , newAgentInitialPrompt = promptText
              }
            , Cmd.none
            )

        SetExtensionsTab tab ->
            let
                searchCmd =
                    if tab == MarketplaceExtensionsTab && List.isEmpty model.marketplaceResults then
                        Ports.sendCmd "search_marketplace" [ ( "query", Encode.string model.marketplaceQuery ) ]

                    else
                        Cmd.none
            in
            ( { model
                | extensionsTab = tab
                , marketplaceLoading = tab == MarketplaceExtensionsTab && List.isEmpty model.marketplaceResults
              }
            , searchCmd
            )

        SelectExtension extId ->
            ( { model | selectedExtensionId = Just extId, extensionsTab = InstalledExtensionsTab }, Cmd.none )

        UpdateMarketplaceQuery q ->
            ( { model | marketplaceQuery = q }, Cmd.none )

        SubmitMarketplaceSearch ->
            ( { model | marketplaceLoading = True, extensionsTab = MarketplaceExtensionsTab }
            , Ports.sendCmd "search_marketplace" [ ( "query", Encode.string model.marketplaceQuery ) ]
            )

        InstallMarketplaceExt item ->
            ( { model | toast = Just ("Installing " ++ item.displayName ++ "…") }
            , Ports.sendCmd "install_marketplace_extension"
                [ ( "namespace", Encode.string item.namespace )
                , ( "name", Encode.string item.name )
                , ( "downloadUrl"
                  , case item.downloadUrl of
                        Just u ->
                            Encode.string u

                        Nothing ->
                            Encode.null
                  )
                , ( "workspace", encodeWorkspaceOpt model.workspace )
                ]
            )

        InstallStarterExtensionPack ->
            ( { model
                | toast = Just "Installing Tokyo Night & Spec Companion…"
                , extensionsTab = InstalledExtensionsTab
              }
            , Ports.sendCmd "install_starter_pack"
                [ ( "workspace", encodeWorkspaceOpt model.workspace ) ]
            )

        ImportLocalVsCodeExts ->
            ( { model
                | toast = Just "Scanning ~/.vscode/extensions…"
                , extensionsTab = InstalledExtensionsTab
              }
            , Ports.sendCmd "import_vscode_extensions"
                [ ( "workspace", encodeWorkspaceOpt model.workspace ) ]
            )

        ToggleVsixPathForm open ->
            ( { model | vsixInstallOpen = open }, Cmd.none )

        UpdateVsixPathInput val ->
            ( { model | vsixPathInput = val }, Cmd.none )

        SubmitInstallVsixPath ->
            let
                p =
                    String.trim model.vsixPathInput
            in
            if p == "" then
                ( model, Cmd.none )

            else
                ( { model
                    | vsixInstallOpen = False
                    , vsixPathInput = ""
                    , toast = Just ("Installing " ++ p ++ "…")
                  }
                , Ports.sendCmd "install_vsix_path"
                    [ ( "path", Encode.string p )
                    , ( "workspace", encodeWorkspaceOpt model.workspace )
                    ]
                )

        ToggleExtensionEnabled extId enabled ->
            ( model
            , Ports.sendCmd "toggle_extension"
                [ ( "extensionId", Encode.string extId )
                , ( "enabled", Encode.bool enabled )
                , ( "workspace", encodeWorkspaceOpt model.workspace )
                ]
            )

        UninstallExtension extId ->
            ( { model
                | selectedExtensionId =
                    if model.selectedExtensionId == Just extId then
                        Nothing

                    else
                        model.selectedExtensionId
              }
            , Ports.sendCmd "remove_extension"
                [ ( "extensionId", Encode.string extId )
                , ( "workspace", encodeWorkspaceOpt model.workspace )
                ]
            )

        UpdateExtSettingBool key val ->
            ( model
            , Ports.sendCmd "update_extension_setting"
                [ ( "key", Encode.string key )
                , ( "value", Encode.bool val )
                , ( "workspace", encodeWorkspaceOpt model.workspace )
                ]
            )

        UpdateExtSettingString key val ->
            ( model
            , Ports.sendCmd "update_extension_setting"
                [ ( "key", Encode.string key )
                , ( "value", Encode.string val )
                , ( "workspace", encodeWorkspaceOpt model.workspace )
                ]
            )

        ExecuteExtCommand cmdId ->
            ( { model | commandPaletteOpen = False }
            , Ports.sendCmd "ext_execute_command"
                [ ( "command", Encode.string cmdId )
                , ( "args", Encode.list identity [] )
                ]
            )

        ToggleExtOutput open ->
            ( { model | extOutputOpen = open }, Cmd.none )

        CloseExtWebview ->
            ( { model | extWebview = Nothing }, Cmd.none )

        ToggleCommandPalette open ->
            ( { model
                | commandPaletteOpen = open
                , commandPaletteQuery =
                    if open then
                        ""

                    else
                        model.commandPaletteQuery
              }
            , Cmd.none
            )

        UpdateCommandPaletteQuery q ->
            ( { model | commandPaletteQuery = q }, Cmd.none )

        SubmitCommandPalette ->
            case List.head (matchingPaletteCommands model) of
                Just top ->
                    update top.msg { model | commandPaletteOpen = False }

                Nothing ->
                    ( model, Cmd.none )


findActiveRunningAgent : Model -> Maybe PtySession
findActiveRunningAgent model =
    let
        selectedRunning =
            model.selectedAgentId
                |> Maybe.andThen
                    (\sid ->
                        model.ptySessions
                            |> List.filter (\s -> s.id == sid && s.kind == "agent" && s.running)
                            |> List.head
                    )
    in
    case selectedRunning of
        Just found ->
            Just found

        Nothing ->
            model.ptySessions
                |> List.filter (\s -> s.kind == "agent" && s.running)
                |> List.head



-- INBOUND PORT DISPATCH
-- Spec: ENG-2, GIT-1, FIL-8


handleInbound : Decode.Value -> Model -> ( Model, Cmd Msg )
handleInbound rawVal model =
    case Decode.decodeValue Decoders.envelopeDecoder rawVal of
        Err err ->
            ( { model | errorBanner = Just ("Port decode error: " ++ Decode.errorToString err) }
            , Cmd.none
            )

        Ok env ->
            if not env.ok then
                ( { model | errorBanner = Just (Maybe.withDefault ("Command failed: " ++ env.tag) env.error) }
                , Cmd.none
                )

            else
                case env.tag of
                    "bootstrap" ->
                        case Decode.decodeValue Decoders.bootstrapDecoder env.data of
                            Ok boot ->
                                let
                                    nextModel =
                                        { model
                                            | workspace = boot.workspace
                                            , recentWorkspaces = boot.recentWorkspaces
                                            , theme = boot.theme
                                            , isDev = model.isDev || boot.isDev
                                            , errorBanner = Nothing
                                        }

                                    initBrowseCmd =
                                        if boot.workspace == Nothing && model.directoryListing == Nothing then
                                            cmdBrowseDirectories Nothing

                                        else
                                            Cmd.none
                                in
                                ( nextModel, Cmd.batch [ refreshAllForWorkspace nextModel, initBrowseCmd ] )

                            Err err ->
                                ( { model | errorBanner = Just (Decode.errorToString err) }, Cmd.none )

                    "directoryListing" ->
                        case Decode.decodeValue Decoders.directoryListingDecoder env.data of
                            Ok listing ->
                                ( { model | directoryListing = Just listing }, Cmd.none )

                            Err err ->
                                ( { model | errorBanner = Just (Decode.errorToString err) }, Cmd.none )

                    "fileTree" ->
                        case Decode.decodeValue Decoders.fileTreeDecoder env.data of
                            Ok tree ->
                                ( { model | fileTree = Just tree }, Cmd.none )

                            Err err ->
                                ( { model | errorBanner = Just (Decode.errorToString err) }, Cmd.none )

                    "fileOpened" ->
                        case Decode.decodeValue Decoders.openedFileDecoder env.data of
                            Ok opened ->
                                applyIncomingOpenedFile opened model

                            Err err ->
                                ( { model | errorBanner = Just (Decode.errorToString err) }, Cmd.none )

                    "fileSaved" ->
                        case Decode.decodeValue Decoders.openedFileDecoder env.data of
                            Ok saved ->
                                let
                                    nextBuf =
                                        case model.activeBuffer of
                                            Just cur ->
                                                if cur.path == saved.path then
                                                    { cur
                                                        | savedContent = saved.content
                                                        , dirty = cur.currentContent /= saved.content
                                                        , diskVersion = saved.diskVersion
                                                        , diskConflict = Nothing
                                                        , gutter = saved.gutter
                                                        , sizeBytes = saved.sizeBytes
                                                        , imageDataUrl = saved.imageDataUrl
                                                    }

                                                else
                                                    toNewBuffer saved 0

                                            Nothing ->
                                                toNewBuffer saved 0
                                in
                                ( { model
                                    | activeBuffer = Just nextBuf
                                    , toast = Just ("Saved " ++ saved.path)
                                  }
                                , refreshGitAndTreeOnly model
                                )

                            Err err ->
                                ( { model | errorBanner = Just (Decode.errorToString err) }, Cmd.none )

                    "fileCreated" ->
                        case Decode.decodeValue Decoders.openedFileDecoder env.data of
                            Ok created ->
                                ( { model
                                    | activeBuffer = Just (toNewBuffer created 1)
                                    , surface = FilesSurface
                                    , toast = Just ("Created " ++ created.path)
                                  }
                                , refreshGitAndTreeOnly model
                                )

                            Err err ->
                                ( { model | errorBanner = Just (Decode.errorToString err) }, Cmd.none )

                    "gitOverview" ->
                        case Decode.decodeValue Decoders.gitOverviewDecoder env.data of
                            Ok git ->
                                let
                                    keepSelected =
                                        model.selectedGitFile
                                            |> Maybe.andThen
                                                (\sel ->
                                                    if List.any (\f -> f.path == sel) git.files then
                                                        Just sel

                                                    else
                                                        Nothing
                                                )

                                    nextSelected =
                                        case keepSelected of
                                            Just s ->
                                                Just s

                                            Nothing ->
                                                git.files |> List.head |> Maybe.map .path

                                    diffCmd =
                                        case ( model.workspace, nextSelected ) of
                                            ( Just ws, Just selPath ) ->
                                                cmdGitFileDiff ws.path model.gitMode model.gitTarget selPath

                                            _ ->
                                                Cmd.none
                                in
                                ( { model
                                    | gitOverview = Just git
                                    , selectedGitFile = nextSelected
                                    , selectedGitDiff =
                                        if nextSelected == Nothing then
                                            Nothing

                                        else
                                            model.selectedGitDiff
                                  }
                                , diffCmd
                                )

                            Err err ->
                                ( { model | errorBanner = Just (Decode.errorToString err) }, Cmd.none )

                    "gitFileDiff" ->
                        case Decode.decodeValue Decoders.fileDiffDecoder env.data of
                            Ok fd ->
                                ( { model | selectedGitDiff = Just fd }, Cmd.none )

                            Err err ->
                                ( { model | errorBanner = Just (Decode.errorToString err) }, Cmd.none )

                    "specLoaded" ->
                        case Decode.decodeValue Decoders.loadedSpecDecoder env.data of
                            Ok sp ->
                                let
                                    validNode =
                                        if Dict.member model.selectedSpecNode sp.nodes then
                                            model.selectedSpecNode

                                        else
                                            ""
                                in
                                ( { model
                                    | loadedSpec = Just sp
                                    , selectedSpecNode = validNode
                                  }
                                , Cmd.none
                                )

                            Err err ->
                                ( { model | errorBanner = Just (Decode.errorToString err) }, Cmd.none )

                    "specCompared" ->
                        case Decode.decodeValue Decoders.specDiffDecoder env.data of
                            Ok diff ->
                                ( { model | specComparison = Just diff }, Cmd.none )

                            Err err ->
                                ( { model | errorBanner = Just (Decode.errorToString err) }, Cmd.none )

                    "reworkReviewed" ->
                        case Decode.decodeValue Decoders.reworkReviewDecoder env.data of
                            Ok rev ->
                                let
                                    nextForm =
                                        case model.reworkForm of
                                            ReviewReworkModal st ->
                                                ReviewReworkModal { st | review = Just rev, loading = False }

                                            other ->
                                                other
                                in
                                ( { model | reworkForm = nextForm }, Cmd.none )

                            Err err ->
                                ( { model | errorBanner = Just (Decode.errorToString err) }, Cmd.none )

                    "reworkApplied" ->
                        case Decode.decodeValue Decoders.loadedSpecDecoder env.data of
                            Ok sp ->
                                ( { model
                                    | loadedSpec = Just sp
                                    , reworkForm = NoReworkForm
                                    , toast = Just "Wrote changes directly to .spec/"
                                  }
                                , refreshGitAndTreeOnly model
                                )

                            Err err ->
                                ( { model | errorBanner = Just (Decode.errorToString err) }, Cmd.none )

                    "agentClis" ->
                        case Decode.decodeValue Decoders.agentCliListDecoder env.data of
                            Ok presets ->
                                let
                                    firstInstalled =
                                        presets
                                            |> List.filter (\p -> p.installed && p.id /= "custom")
                                            |> List.head
                                in
                                ( { model
                                    | agentClis = presets
                                    , newAgentCliId =
                                        firstInstalled |> Maybe.map .id |> Maybe.withDefault model.newAgentCliId
                                    , newAgentCommand =
                                        firstInstalled |> Maybe.map .command |> Maybe.withDefault model.newAgentCommand
                                  }
                                , Cmd.none
                                )

                            Err err ->
                                ( { model | errorBanner = Just (Decode.errorToString err) }, Cmd.none )

                    "ptySessions" ->
                        case Decode.decodeValue Decoders.ptySessionListDecoder env.data of
                            Ok list ->
                                let
                                    firstAgent =
                                        list |> List.filter (\s -> s.kind == "agent") |> List.head |> Maybe.map .id

                                    firstTerm =
                                        list |> List.filter (\s -> s.kind == "terminal") |> List.head |> Maybe.map .id
                                in
                                ( { model
                                    | ptySessions = list
                                    , selectedAgentId =
                                        case model.selectedAgentId of
                                            Just cur ->
                                                if List.any (\s -> s.id == cur) list then
                                                    Just cur

                                                else
                                                    firstAgent

                                            Nothing ->
                                                firstAgent
                                    , activeTerminalId =
                                        case model.activeTerminalId of
                                            Just cur ->
                                                if List.any (\s -> s.id == cur) list then
                                                    Just cur

                                                else
                                                    firstTerm

                                            Nothing ->
                                                firstTerm
                                  }
                                , Cmd.none
                                )

                            Err err ->
                                ( { model | errorBanner = Just (Decode.errorToString err) }, Cmd.none )

                    "agentSpawned" ->
                        case Decode.decodeValue Decoders.ptySessionDecoder env.data of
                            Ok sess ->
                                ( { model
                                    | ptySessions = model.ptySessions ++ [ sess ]
                                    , selectedAgentId = Just sess.id
                                    , surface = AgentsSurface
                                    , toast = Just ("Started " ++ sess.title)
                                  }
                                , Cmd.none
                                )

                            Err err ->
                                ( { model | errorBanner = Just (Decode.errorToString err) }, Cmd.none )

                    "shellSpawned" ->
                        case Decode.decodeValue Decoders.ptySessionDecoder env.data of
                            Ok sess ->
                                ( { model
                                    | ptySessions = model.ptySessions ++ [ sess ]
                                    , activeTerminalId = Just sess.id
                                    , terminalDockOpen = True
                                  }
                                , Cmd.none
                                )

                            Err err ->
                                ( { model | errorBanner = Just (Decode.errorToString err) }, Cmd.none )

                    "ptyExited" ->
                        case Decode.decodeValue Decoders.ptyExitDecoder env.data of
                            Ok notice ->
                                let
                                    updated =
                                        List.map
                                            (\s ->
                                                if s.id == notice.sessionId then
                                                    { s | running = False, exitCode = notice.exitCode }

                                                else
                                                    s
                                            )
                                            model.ptySessions
                                in
                                ( { model | ptySessions = updated }, Cmd.none )

                            Err _ ->
                                ( model, Cmd.none )

                    "ptyStopped" ->
                        ( model
                        , case model.workspace of
                            Just ws ->
                                cmdListPtySessions ws.path

                            Nothing ->
                                Cmd.none
                        )

                    "promptSentToAgent" ->
                        ( { model | toast = Just "Sent prompt into agent PTY" }, Cmd.none )

                    "specTaskPrepared" ->
                        case Decode.decodeValue Decoders.specTaskPreparedDecoder env.data of
                            Ok ( taskTitle, taskPrompt ) ->
                                update (DispatchTaskToAgent taskTitle taskPrompt) model

                            Err err ->
                                ( { model | errorBanner = Just (Decode.errorToString err) }, Cmd.none )

                    "extensionsLoaded" ->
                        case Decode.decodeValue Decoders.extensionsSnapshotDecoder env.data of
                            Ok snap ->
                                let
                                    nextSel =
                                        case model.selectedExtensionId of
                                            Just cur ->
                                                if List.any (\e -> e.id == cur) snap.extensions then
                                                    Just cur

                                                else
                                                    List.head snap.extensions |> Maybe.map .id

                                            Nothing ->
                                                List.head snap.extensions |> Maybe.map .id
                                in
                                ( { model
                                    | extensionsSnapshot = Just snap
                                    , selectedExtensionId = nextSel
                                  }
                                , Cmd.none
                                )

                            Err err ->
                                ( { model | errorBanner = Just (Decode.errorToString err) }, Cmd.none )

                    "marketplaceResults" ->
                        case Decode.decodeValue Decoders.marketplaceListDecoder env.data of
                            Ok list ->
                                ( { model | marketplaceResults = list, marketplaceLoading = False }, Cmd.none )

                            Err err ->
                                ( { model | marketplaceLoading = False, errorBanner = Just (Decode.errorToString err) }, Cmd.none )

                    "extCommandExecuted" ->
                        ( model, Cmd.none )

                    "extEvent" ->
                        handleExtHostEvent env.data model

                    "repoUpdated" ->
                        let
                            changedPaths =
                                Decode.decodeValue Decoders.repoUpdatedPathsDecoder env.data
                                    |> Result.withDefault []

                            pulseLabel =
                                case List.head changedPaths of
                                    Just first ->
                                        if List.length changedPaths > 1 then
                                            first ++ " +" ++ String.fromInt (List.length changedPaths - 1)

                                        else
                                            first

                                    Nothing ->
                                        "updated"

                            openPathCmd =
                                case ( model.workspace, model.activeBuffer ) of
                                    ( Just ws, Just buf ) ->
                                        if List.isEmpty changedPaths || List.member buf.path changedPaths || List.any (String.startsWith ".git/") changedPaths then
                                            Ports.sendCmd "read_file"
                                                [ ( "workspace", Encode.string ws.path )
                                                , ( "path", Encode.string buf.path )
                                                ]

                                        else
                                            Cmd.none

                                    _ ->
                                        Cmd.none
                        in
                        ( { model
                            | lastWatchPulse = Just pulseLabel
                            , pendingCheckOnDiskChange = model.activeBuffer /= Nothing
                          }
                        , Cmd.batch [ refreshAllForWorkspace model, openPathCmd ]
                        )

                    "shortcut" ->
                        case Decode.decodeValue Decode.string env.data of
                            Ok action ->
                                handleShortcut action model

                            Err _ ->
                                ( model, Cmd.none )

                    _ ->
                        ( model, Cmd.none )


handleShortcut : String -> Model -> ( Model, Cmd Msg )
handleShortcut action model =
    case action of
        "surface:files" ->
            ( { model | surface = FilesSurface }, Cmd.none )

        "surface:git" ->
            ( { model | surface = GitSurface }, Cmd.none )

        "surface:spec" ->
            ( { model | surface = SpecSurface }, Cmd.none )

        "surface:agents" ->
            ( { model | surface = AgentsSurface }, Cmd.none )

        "surface:extensions" ->
            ( { model | surface = ExtensionsSurface }, Cmd.none )

        "commandPalette" ->
            ( { model | commandPaletteOpen = not model.commandPaletteOpen, commandPaletteQuery = "" }, Cmd.none )

        "toggleTerminal" ->
            update ToggleTerminalDock model

        "quickJump" ->
            ( { model | quickJumpOpen = not model.quickJumpOpen, quickJumpQuery = "" }, Cmd.none )

        "saveFile" ->
            update SaveActiveFile model

        "refresh" ->
            update RefreshWorkspace model

        "escape" ->
            if model.specLightbox /= Nothing then
                ( { model | specLightbox = Nothing }, Cmd.none )

            else if model.commandPaletteOpen then
                ( { model | commandPaletteOpen = False }, Cmd.none )

            else if model.extWebview /= Nothing then
                ( { model | extWebview = Nothing }, Cmd.none )

            else if model.quickJumpOpen then
                ( { model | quickJumpOpen = False }, Cmd.none )

            else if model.workspaceModalOpen then
                ( { model | workspaceModalOpen = False }, Cmd.none )

            else if model.newAgentOpen && List.any (\s -> s.kind == "agent") model.ptySessions then
                ( { model | newAgentOpen = False }, Cmd.none )

            else
                case model.reworkForm of
                    ReviewReworkModal _ ->
                        ( { model | reworkForm = NoReworkForm }, Cmd.none )

                    _ ->
                        ( model, Cmd.none )

        "arrowLeft" ->
            if model.specLightbox /= Nothing then
                update (StepSpecLightbox -1) model

            else
                ( model, Cmd.none )

        "arrowRight" ->
            if model.specLightbox /= Nothing then
                update (StepSpecLightbox 1) model

            else
                ( model, Cmd.none )

        _ ->
            ( model, Cmd.none )


applyIncomingOpenedFile : OpenedFilePayload -> Model -> ( Model, Cmd Msg )
applyIncomingOpenedFile opened model =
    case ( model.pendingCheckOnDiskChange, model.activeBuffer ) of
        ( True, Just cur ) ->
            if cur.path == opened.path then
                if opened.diskVersion == cur.diskVersion then
                    -- Only Git gutter markers may have changed (for example after `git commit`).
                    ( { model
                        | pendingCheckOnDiskChange = False
                        , activeBuffer = Just { cur | gutter = opened.gutter }
                      }
                    , Cmd.none
                    )

                else if not cur.dirty then
                    -- Spec: FIL-8 — clean buffer reloads external agent edits automatically.
                    ( { model
                        | pendingCheckOnDiskChange = False
                        , activeBuffer =
                            Just
                                { cur
                                    | savedContent = opened.content
                                    , currentContent = opened.content
                                    , diskVersion = opened.diskVersion
                                    , diskConflict = Nothing
                                    , gutter = opened.gutter
                                    , sizeBytes = opened.sizeBytes
                                    , revision = cur.revision + 1
                                }
                      }
                    , Cmd.none
                    )

                else
                    -- Spec: FIL-8 — dirty buffer preserves user edits and raises conflict banner.
                    ( { model
                        | pendingCheckOnDiskChange = False
                        , activeBuffer = Just { cur | diskConflict = Just opened }
                      }
                    , Cmd.none
                    )

            else
                ( { model
                    | pendingCheckOnDiskChange = False
                    , activeBuffer = Just (toNewBuffer opened model.pendingJumpLine)
                    , pendingJumpLine = 0
                  }
                , Cmd.none
                )

        _ ->
            let
                nextRev =
                    model.activeBuffer |> Maybe.map (\b -> b.revision + 1) |> Maybe.withDefault 1
            in
            ( { model
                | pendingCheckOnDiskChange = False
                , activeBuffer = Just (toNewBufferWithRev opened model.pendingJumpLine nextRev)
                , pendingJumpLine = 0
              }
            , Cmd.none
            )


toNewBuffer : OpenedFilePayload -> Int -> EditorBuffer
toNewBuffer opened jumpLine =
    toNewBufferWithRev opened jumpLine 1


toNewBufferWithRev : OpenedFilePayload -> Int -> Int -> EditorBuffer
toNewBufferWithRev opened jumpLine rev =
    { path = opened.path
    , name = opened.name
    , language = opened.language
    , sizeBytes = opened.sizeBytes
    , editable = opened.editable
    , uneditableReason = opened.uneditableReason
    , isImage = opened.isImage
    , imageMime = opened.imageMime
    , imageDataUrl = opened.imageDataUrl
    , viewSvgSource = False
    , imageZoom = 0
    , imageBackdrop = "checker"
    , imageDimensions = Nothing
    , savedContent = opened.content
    , currentContent = opened.content
    , dirty = False
    , diskVersion = opened.diskVersion
    , diskConflict = Nothing
    , gutter = opened.gutter
    , revision = rev
    , cursorLine = Basics.max 1 jumpLine
    , cursorCol = 1
    , jumpToLine = jumpLine
    }


openFileCmd : Model -> String -> Int -> ( Model, Cmd Msg )
openFileCmd model relPath jumpLine =
    case model.workspace of
        Nothing ->
            ( model, Cmd.none )

        Just ws ->
            let
                expandedAncestors =
                    ancestorsOfPath relPath
                        |> List.foldl Set.insert model.expandedDirs
            in
            ( { model
                | expandedDirs = expandedAncestors
                , pendingCheckOnDiskChange = False
                , pendingJumpLine = jumpLine
              }
            , Ports.sendCmd "read_file"
                [ ( "workspace", Encode.string ws.path )
                , ( "path", Encode.string relPath )
                ]
            )


ancestorsOfPath : String -> List String
ancestorsOfPath path =
    let
        parts =
            String.split "/" path

        dirParts =
            List.take (Basics.max 0 (List.length parts - 1)) parts
    in
    List.foldl
        (\seg ( prefix, acc ) ->
            let
                next =
                    if prefix == "" then
                        seg

                    else
                        prefix ++ "/" ++ seg
            in
            ( next, next :: acc )
        )
        ( "", [] )
        dirParts
        |> Tuple.second



-- REWORK SUBMISSION HELPERS
-- Spec: charter.RWK-2, charter.RWK-3, charter.RWK-6


submitReworkForm : Model -> ( Model, Cmd Msg )
submitReworkForm model =
    case ( model.workspace, model.loadedSpec ) of
        ( Just ws, Just spec ) ->
            let
                getItem itemId =
                    Dict.get itemId spec.nodes
                        |> Maybe.andThen .item
                        |> Maybe.withDefault (emptySpecItem (if itemId == "" then ws.name else itemId))

                saveCmd itemId nextItem selectAfter =
                    ( { model | reworkForm = NoReworkForm, selectedSpecNode = selectAfter }
                    , Ports.sendCmd "save_rework_item"
                        [ ( "workspace", Encode.string ws.path )
                        , ( "itemId", Encode.string itemId )
                        , ( "item", Decoders.encodeSpecItem nextItem )
                        ]
                    )
            in
            case model.reworkForm of
                EditPartForm f ->
                    let
                        base =
                            getItem f.itemId

                        nextItem =
                            { base
                                | title = String.trim f.title
                                , summary = nonEmptyMaybe f.summary
                                , layout =
                                    if f.layout == "board" then
                                        Just "board"

                                    else
                                        Nothing
                                , description = nonEmptyMaybe f.description
                                , dependsOn = parseRefList f.dependsOnText
                                , related = parseRefList f.relatedText
                                , deprecation =
                                    if f.deprecated then
                                        Just
                                            { reason = String.trim f.deprecationReason
                                            , replacedBy =
                                                base.deprecation
                                                    |> Maybe.map .replacedBy
                                                    |> Maybe.withDefault []
                                            }

                                    else
                                        Nothing
                            }
                    in
                    saveCmd f.itemId nextItem f.itemId

                AddPartForm f ->
                    let
                        cleanSlug =
                            f.slug |> String.trim |> String.replace " " "-"

                        newId =
                            if f.parentId == "" then
                                cleanSlug

                            else
                                f.parentId ++ "/" ++ cleanSlug

                        newItem =
                            { schema = Nothing
                            , title = String.trim f.title
                            , summary = nonEmptyMaybe f.summary
                            , deprecation = Nothing
                            , order = Nothing
                            , layout =
                                if f.layout == "board" then
                                    Just "board"

                                else
                                    Nothing
                            , description = nonEmptyMaybe f.description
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
                    in
                    saveCmd newId newItem newId

                AddRequirementForm f ->
                    let
                        base =
                            getItem f.itemId

                        added =
                            { id = String.trim f.reqId
                            , text = String.trim f.text
                            , level =
                                if f.level == "must" then
                                    Nothing

                                else
                                    Just f.level
                            , version = Nothing
                            , history = []
                            , dependsOn = parseRefList f.dependsOnText
                            , related = []
                            , deprecation = Nothing
                            }
                    in
                    saveCmd f.itemId { base | requirements = base.requirements ++ [ added ] } f.itemId

                ReviseRequirementForm f ->
                    let
                        base =
                            getItem f.itemId

                        prevVer =
                            Maybe.withDefault 1 f.original.version

                        revised =
                            if f.meaningChanged then
                                { id = f.original.id
                                , text = String.trim f.text
                                , level =
                                    if f.level == "must" then
                                        Nothing

                                    else
                                        Just f.level
                                , version = Just (prevVer + 1)
                                , history =
                                    f.original.history
                                        ++ [ { version = prevVer
                                             , text = f.original.text
                                             , level = f.original.level
                                             , reason = String.trim f.reason
                                             , date = Nothing
                                             }
                                           ]
                                , dependsOn = parseRefList f.dependsOnText
                                , related = parseRefList f.relatedText
                                , deprecation = f.original.deprecation
                                }

                            else
                                { id = f.original.id
                                , text = String.trim f.text
                                , level =
                                    if f.level == "must" then
                                        Nothing

                                    else
                                        Just f.level
                                , version = f.original.version
                                , history = f.original.history
                                , dependsOn = parseRefList f.dependsOnText
                                , related = parseRefList f.relatedText
                                , deprecation = f.original.deprecation
                                }

                        nextReqs =
                            List.map
                                (\r ->
                                    if r.id == f.original.id then
                                        revised

                                    else
                                        r
                                )
                                base.requirements
                    in
                    saveCmd f.itemId { base | requirements = nextReqs } f.itemId

                DeprecateRequirementForm f ->
                    let
                        base =
                            getItem f.itemId

                        nextReqs =
                            List.map
                                (\r ->
                                    if r.id == f.original.id then
                                        { r
                                            | deprecation =
                                                Just
                                                    { reason = String.trim f.reason
                                                    , replacedBy = parseHashRefList f.replacedByText
                                                    }
                                        }

                                    else
                                        r
                                )
                                base.requirements
                    in
                    saveCmd f.itemId { base | requirements = nextReqs } f.itemId

                AddStoryForm f ->
                    let
                        base =
                            getItem f.itemId

                        added =
                            if f.isDirectIntent then
                                { id = String.trim f.storyId
                                , asWho = Nothing
                                , want = Nothing
                                , soThat = Nothing
                                , text = Just (String.trim f.directText)
                                , requirements = parseHashRefList f.requirementsText
                                , related = parseRefList f.relatedText
                                , deprecation = Nothing
                                }

                            else
                                { id = String.trim f.storyId
                                , asWho = Just (String.trim f.asWho)
                                , want = Just (String.trim f.want)
                                , soThat = nonEmptyMaybe f.soThat
                                , text = Nothing
                                , requirements = parseHashRefList f.requirementsText
                                , related = parseRefList f.relatedText
                                , deprecation = Nothing
                                }
                    in
                    saveCmd f.itemId { base | stories = base.stories ++ [ added ] } f.itemId

                ReviseStoryForm f ->
                    let
                        base =
                            getItem f.itemId

                        orig =
                            f.original

                        updated =
                            if f.isDirectIntent then
                                { orig
                                    | asWho = Nothing
                                    , want = Nothing
                                    , soThat = Nothing
                                    , text = Just (String.trim f.directText)
                                    , requirements = parseHashRefList f.requirementsText
                                    , related = parseRefList f.relatedText
                                }

                            else
                                { orig
                                    | asWho = Just (String.trim f.asWho)
                                    , want = Just (String.trim f.want)
                                    , soThat = nonEmptyMaybe f.soThat
                                    , text = Nothing
                                    , requirements = parseHashRefList f.requirementsText
                                    , related = parseRefList f.relatedText
                                }

                        nextStories =
                            List.map
                                (\s ->
                                    if s.id == f.original.id then
                                        updated

                                    else
                                        s
                                )
                                base.stories
                    in
                    saveCmd f.itemId { base | stories = nextStories } f.itemId

                DeprecateStoryForm f ->
                    let
                        base =
                            getItem f.itemId

                        nextStories =
                            List.map
                                (\s ->
                                    if s.id == f.original.id then
                                        { s | deprecation = Just { reason = String.trim f.reason, replacedBy = [] } }

                                    else
                                        s
                                )
                                base.stories
                    in
                    saveCmd f.itemId { base | stories = nextStories } f.itemId

                AddValueForm f ->
                    let
                        base =
                            getItem f.itemId

                        ( rawVal, disp, listItems ) =
                            encodeTypedValue f.valueType f.valueText

                        ( rawDarkVal, darkStrVal, darkListVal ) =
                            encodeTypedDark f.valueType f.dark

                        added =
                            { id = String.trim f.valId
                            , valueType = f.valueType
                            , rawValue = rawVal
                            , displayValue = disp
                            , listItems = listItems
                            , rawDark = rawDarkVal
                            , dark = darkStrVal
                            , darkList = darkListVal
                            , unit =
                                if f.valueType == "number" then
                                    nonEmptyMaybe f.unit

                                else
                                    Nothing
                            , description = nonEmptyMaybe f.description
                            , related = []
                            , deprecation = Nothing
                            , history = []
                            }
                    in
                    saveCmd f.itemId { base | values = base.values ++ [ added ] } f.itemId

                ReviseValueForm f ->
                    let
                        base =
                            getItem f.itemId

                        orig =
                            f.original

                        ( rawVal, disp, listItems ) =
                            encodeTypedValue orig.valueType f.valueText

                        ( rawDarkVal, darkStrVal, darkListVal ) =
                            encodeTypedDark orig.valueType f.dark

                        valChanged =
                            disp /= orig.displayValue || darkStrVal /= orig.dark

                        nextHist =
                            if valChanged && String.trim f.reason /= "" then
                                orig.history
                                    ++ [ { rawValue = orig.rawValue
                                         , displayValue = orig.displayValue
                                         , rawDark = orig.rawDark
                                         , dark = orig.dark
                                         , darkList = orig.darkList
                                         , reason = String.trim f.reason
                                         , date = Nothing
                                         }
                                       ]

                            else
                                orig.history

                        updated =
                            { orig
                                | rawValue = rawVal
                                , displayValue = disp
                                , listItems = listItems
                                , rawDark = rawDarkVal
                                , dark = darkStrVal
                                , darkList = darkListVal
                                , unit =
                                    if orig.valueType == "number" then
                                        nonEmptyMaybe f.unit

                                    else
                                        Nothing
                                , description = nonEmptyMaybe f.description
                                , history = nextHist
                            }

                        nextVals =
                            List.map
                                (\v ->
                                    if v.id == orig.id then
                                        updated

                                    else
                                        v
                                )
                                base.values
                    in
                    saveCmd f.itemId { base | values = nextVals } f.itemId

                DeprecateValueForm f ->
                    let
                        base =
                            getItem f.itemId

                        nextVals =
                            List.map
                                (\v ->
                                    if v.id == f.original.id then
                                        { v | deprecation = Just { reason = String.trim f.reason, replacedBy = [] } }

                                    else
                                        v
                                )
                                base.values
                    in
                    saveCmd f.itemId { base | values = nextVals } f.itemId

                AddFigureForm f ->
                    let
                        base =
                            getItem f.itemId

                        added =
                            { id = nonEmptyMaybe f.figId
                            , src = String.trim f.src
                            , alt = nonEmptyMaybe f.alt
                            , caption = nonEmptyMaybe f.caption
                            , dependsOn = parseRefList f.dependsOnText
                            , related = parseRefList f.relatedText
                            , deprecation = Nothing
                            }
                    in
                    saveCmd f.itemId { base | figures = base.figures ++ [ added ] } f.itemId

                ReviseFigureForm f ->
                    let
                        base =
                            getItem f.itemId

                        matchesFig fig =
                            case f.original.id of
                                Just oid ->
                                    fig.id == Just oid

                                Nothing ->
                                    fig.src == f.originalSrc

                        updated =
                            { id = nonEmptyMaybe f.figId
                            , src = String.trim f.src
                            , alt = nonEmptyMaybe f.alt
                            , caption = nonEmptyMaybe f.caption
                            , dependsOn = parseRefList f.dependsOnText
                            , related = parseRefList f.relatedText
                            , deprecation = f.original.deprecation
                            }

                        nextFigs =
                            List.map
                                (\fig ->
                                    if matchesFig fig then
                                        updated

                                    else
                                        fig
                                )
                                base.figures
                    in
                    saveCmd f.itemId { base | figures = nextFigs } f.itemId

                DeprecateFigureForm f ->
                    let
                        base =
                            getItem f.itemId

                        matchesFig fig =
                            case f.original.id of
                                Just oid ->
                                    fig.id == Just oid

                                Nothing ->
                                    fig.src == f.originalSrc

                        nextFigs =
                            List.map
                                (\fig ->
                                    if matchesFig fig then
                                        { fig
                                            | deprecation =
                                                Just
                                                    { reason = String.trim f.reason
                                                    , replacedBy = parseRefList f.replacedByText
                                                    }
                                        }

                                    else
                                        fig
                                )
                                base.figures
                    in
                    saveCmd f.itemId { base | figures = nextFigs } f.itemId

                _ ->
                    ( model, Cmd.none )

        _ ->
            ( model, Cmd.none )


encodeTypedValue : String -> String -> ( Encode.Value, String, List String )
encodeTypedValue valueType rawText =
    let
        trimmed =
            String.trim rawText
    in
    case valueType of
        "number" ->
            let
                num =
                    String.toFloat trimmed |> Maybe.withDefault 0
            in
            ( Encode.float num, String.fromFloat num, [] )

        "list" ->
            let
                items =
                    trimmed
                        |> String.split ","
                        |> List.map String.trim
                        |> List.filter (\s -> s /= "")
            in
            ( Encode.list Encode.string items, String.join ", " items, items )

        "palette" ->
            let
                colors =
                    trimmed
                        |> String.split ","
                        |> List.map String.trim
                        |> List.filter (\s -> s /= "")
            in
            ( Encode.list Encode.string colors, String.join ", " colors, colors )

        _ ->
            ( Encode.string trimmed, trimmed, [] )


encodeTypedDark : String -> String -> ( Maybe Encode.Value, Maybe String, List String )
encodeTypedDark valueType rawDarkText =
    let
        trimmed =
            String.trim rawDarkText
    in
    if trimmed == "" then
        ( Nothing, Nothing, [] )

    else
        case valueType of
            "color" ->
                ( Just (Encode.string trimmed), Just trimmed, [] )

            "palette" ->
                let
                    colors =
                        trimmed
                            |> String.split ","
                            |> List.map String.trim
                            |> List.filter (\s -> s /= "")
                in
                if List.isEmpty colors then
                    ( Nothing, Nothing, [] )

                else
                    ( Just (Encode.list Encode.string colors), Just (String.join ", " colors), colors )

            _ ->
                ( Nothing, Nothing, [] )


emptySpecItem : String -> SpecItem
emptySpecItem titleText =
    { schema = Nothing
    , title = titleText
    , summary = Nothing
    , deprecation = Nothing
    , order = Nothing
    , layout = Nothing
    , description = Nothing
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


nonEmptyMaybe : String -> Maybe String
nonEmptyMaybe s =
    let
        t =
            String.trim s
    in
    if t == "" then
        Nothing

    else
        Just t


parseRefList : String -> List String
parseRefList raw =
    raw
        |> String.split ","
        |> List.map String.trim
        |> List.filter (\s -> s /= "")


parseHashRefList : String -> List String
parseHashRefList raw =
    parseRefList raw
        |> List.map
            (\r ->
                if String.startsWith "#" r || String.contains "/" r then
                    r

                else
                    "#" ++ r
            )



-- BACKEND COMMAND BATCHES


refreshAllForWorkspace : Model -> Cmd Msg
refreshAllForWorkspace model =
    case model.workspace of
        Nothing ->
            Cmd.none

        Just ws ->
            Cmd.batch
                [ cmdListFiles ws.path model.includeIgnored
                , cmdGitOverview ws.path model.gitMode model.gitTarget
                , cmdLoadSpec ws.path model.specSource
                , cmdListPtySessions ws.path
                , cmdListExtensions (Just ws.path)
                ]


refreshGitAndTreeOnly : Model -> Cmd Msg
refreshGitAndTreeOnly model =
    case model.workspace of
        Nothing ->
            Cmd.none

        Just ws ->
            Cmd.batch
                [ cmdListFiles ws.path model.includeIgnored
                , cmdGitOverview ws.path model.gitMode model.gitTarget
                ]


cmdListFiles : String -> Bool -> Cmd Msg
cmdListFiles ws includeIgnored =
    Ports.sendCmd "list_files"
        [ ( "workspace", Encode.string ws )
        , ( "includeIgnored", Encode.bool includeIgnored )
        ]


cmdGitOverview : String -> String -> String -> Cmd Msg
cmdGitOverview ws mode target =
    Ports.sendCmd "git_overview"
        [ ( "workspace", Encode.string ws )
        , ( "mode", Encode.string mode )
        , ( "target", Encode.string target )
        ]


cmdGitFileDiff : String -> String -> String -> String -> Cmd Msg
cmdGitFileDiff ws mode target path =
    Ports.sendCmd "git_file_diff"
        [ ( "workspace", Encode.string ws )
        , ( "mode", Encode.string mode )
        , ( "target", Encode.string target )
        , ( "path", Encode.string path )
        ]


cmdLoadSpec : String -> String -> Cmd Msg
cmdLoadSpec ws source =
    Ports.sendCmd "load_spec"
        [ ( "workspace", Encode.string ws )
        , ( "source", Encode.string source )
        ]


cmdCompareSpecs : String -> String -> String -> Cmd Msg
cmdCompareSpecs ws base target =
    Ports.sendCmd "compare_specs"
        [ ( "workspace", Encode.string ws )
        , ( "baseSource", Encode.string base )
        , ( "targetSource", Encode.string target )
        ]


cmdListPtySessions : String -> Cmd Msg
cmdListPtySessions ws =
    Ports.sendCmd "list_pty_sessions"
        [ ( "workspace", Encode.string ws ) ]


cmdListExtensions : Maybe String -> Cmd Msg
cmdListExtensions wsOpt =
    Ports.sendCmd "list_extensions"
        [ ( "workspace"
          , case wsOpt of
                Just p ->
                    Encode.string p

                Nothing ->
                    Encode.null
          )
        ]


encodeWorkspaceOpt : Maybe WorkspaceSummary -> Encode.Value
encodeWorkspaceOpt wsOpt =
    case wsOpt of
        Just ws ->
            Encode.string ws.path

        Nothing ->
            Encode.null


handleExtHostEvent : Decode.Value -> Model -> ( Model, Cmd Msg )
handleExtHostEvent raw model =
    case Decode.decodeValue Decoders.extEventNameDecoder raw of
        Err _ ->
            ( model, Cmd.none )

        Ok ( evName, evData ) ->
            case evName of
                "diagnostics" ->
                    case Decode.decodeValue Decoders.extDiagnosticsEventDecoder evData of
                        Ok ( path, diags ) ->
                            ( { model | extDiagnostics = Dict.insert path diags model.extDiagnostics }
                            , Cmd.none
                            )

                        Err _ ->
                            ( model, Cmd.none )

                "statusBar" ->
                    case Decode.decodeValue Decoders.extStatusBarEventDecoder evData of
                        Ok items ->
                            ( { model | extStatusBar = items }, Cmd.none )

                        Err _ ->
                            ( model, Cmd.none )

                "output" ->
                    case Decode.decodeValue Decoders.extOutputEventDecoder evData of
                        Ok line ->
                            let
                                nextLines =
                                    List.drop (Basics.max 0 (List.length model.extOutputLines - 199)) model.extOutputLines
                                        ++ [ line ]
                            in
                            ( { model | extOutputLines = nextLines }, Cmd.none )

                        Err _ ->
                            ( model, Cmd.none )

                "message" ->
                    case Decode.decodeValue Decoders.extMessageEventDecoder evData of
                        Ok msgText ->
                            ( { model | toast = Just msgText }, Cmd.none )

                        Err _ ->
                            ( model, Cmd.none )

                "webview" ->
                    case Decode.decodeValue Decoders.extWebviewEventDecoder evData of
                        Ok panel ->
                            ( { model | extWebview = Just panel }, Cmd.none )

                        Err _ ->
                            ( model, Cmd.none )

                "createTerminal" ->
                    case model.workspace of
                        Just ws ->
                            ( { model | terminalDockOpen = True }, cmdSpawnShell ws.path )

                        Nothing ->
                            ( model, Cmd.none )

                _ ->
                    ( model, Cmd.none )


cmdBrowseDirectories : Maybe String -> Cmd Msg
cmdBrowseDirectories pathOpt =
    Ports.sendCmd "browse_directories"
        [ ( "path"
          , case pathOpt of
                Just p ->
                    Encode.string p

                Nothing ->
                    Encode.null
          )
        ]


cmdSpawnShell : String -> Cmd Msg
cmdSpawnShell ws =
    Ports.sendCmd "spawn_shell_session"
        [ ( "workspace", Encode.string ws )
        , ( "title", Encode.null )
        , ( "rows", Encode.int 16 )
        , ( "cols", Encode.int 110 )
        ]



-- SHELL VIEW
-- Spec: APP-1, APP-2, APP-3, APP-4


view : Model -> Html Msg
view model =
    let
        gitChangedCount =
            model.gitOverview |> Maybe.map (\g -> List.length g.files) |> Maybe.withDefault 0

        specProblemCount =
            model.loadedSpec |> Maybe.map (\s -> List.length s.problems) |> Maybe.withDefault 0

        runningAgentsCount =
            model.ptySessions
                |> List.filter (\s -> s.kind == "agent" && s.running)
                |> List.length

        openTerminalsCount =
            model.ptySessions
                |> List.filter (\s -> s.kind == "terminal")
                |> List.length

        enabledExtensionsCount =
            model.extensionsSnapshot
                |> Maybe.map (\s -> List.length (List.filter .enabled s.extensions))
                |> Maybe.withDefault 0
    in
    div [ class "atlas-shell" ]
        [ header [ class "topbar" ]
            [ div [ class "topbar-left" ]
                [ span [ class "brand-pill" ]
                    [ span [ class "brand-dot" ] []
                    , text "Atlas"
                    ]
                , if model.isDev then
                    span
                        [ class "dev-badge"
                        , title "Development build (com.madsbuch.atlas.dev) — isolated from installed Atlas RPM"
                        ]
                        [ text "DEV" ]

                  else
                    text ""
                , button [ class "ws-button", onClick (ToggleWorkspaceModal True), title "Switch or open workspace folder" ]
                    [ text (model.workspace |> Maybe.map .name |> Maybe.withDefault "Open Workspace…")
                    , span [ style "color" "var(--fg-muted)", style "font-size" "11px" ] [ text "▾" ]
                    ]
                , case model.workspace of
                    Just ws ->
                        span [ class "ws-path-hint", title ws.path ] [ text ws.path ]

                    Nothing ->
                        text ""
                ]
            , div [ class "topbar-right" ]
                [ span [ class "live-pill", title "Filesystem and .git watcher active" ]
                    [ span [ class "live-dot" ] []
                    , text
                        (case model.lastWatchPulse of
                            Just pulse ->
                                "Live · " ++ pulse

                            Nothing ->
                                "Live watch"
                        )
                    ]
                , button [ class "btn btn-sm", onClick (ToggleCommandPalette True), title "Command Palette (Ctrl+Shift+P / Cmd+Shift+P)" ]
                    [ text "Commands" ]
                , button [ class "btn btn-sm", onClick (ToggleQuickJump True), title "Quick jump to file (Ctrl+P / Cmd+P)" ]
                    [ text "Jump (Ctrl+P)" ]
                , button
                    [ class
                        ("btn btn-sm"
                            ++ (if model.terminalDockOpen then
                                    " btn-active"

                                else
                                    ""
                               )
                        )
                    , onClick ToggleTerminalDock
                    , title "Toggle built-in shell terminal dock (Ctrl+` / Cmd+`)"
                    ]
                    [ text
                        ("Terminal"
                            ++ (if openTerminalsCount > 0 then
                                    " (" ++ String.fromInt openTerminalsCount ++ ")"

                                else
                                    ""
                               )
                        )
                    ]
                , button [ class "btn btn-sm", onClick RefreshWorkspace, title "Refresh workspace (Ctrl+R / Cmd+R)" ]
                    [ text "↻" ]
                , select
                    [ class "select"
                    , style "padding" "3px 7px"
                    , value model.theme
                    , onInput SetTheme
                    , title "Theme (System, Light, Dark, or VS Code Extension Themes)"
                    ]
                    ([ option [ value "system" ] [ text "Theme: System" ]
                     , option [ value "light" ] [ text "Theme: Light" ]
                     , option [ value "dark" ] [ text "Theme: Dark" ]
                     ]
                        ++ (model.extensionsSnapshot
                                |> Maybe.map .themes
                                |> Maybe.withDefault []
                                |> List.map (\t -> option [ value t.id ] [ text ("VS Code: " ++ t.label) ])
                           )
                    )
                ]
            ]
        , case model.errorBanner of
            Just errText ->
                div [ class "banner banner-danger" ]
                    [ span [] [ text errText ]
                    , button [ class "btn btn-sm", onClick DismissError ] [ text "Dismiss" ]
                    ]

            Nothing ->
                text ""
        , div [ class "shell-body" ]
            [ nav [ class "nav-rail", attribute "aria-label" "Primary workspace surfaces" ]
                [ railButton model.surface FilesSurface "Files" "⌘1" 0 False
                , railButton model.surface GitSurface "Git" "⌘2" gitChangedCount False
                , railButton model.surface SpecSurface "Spec" "⌘3" specProblemCount True
                , railButton model.surface AgentsSurface "Agents" "⌘4" runningAgentsCount False
                , railButton model.surface ExtensionsSurface "Exts" "⌘5" enabledExtensionsCount False
                , div [ class "rail-spacer" ] []
                ]
            , div [ class "surface-column" ]
                [ main_ [ class "surface-host" ]
                    [ case model.workspace of
                        Nothing ->
                            if model.surface == ExtensionsSurface then
                                ExtensionsView.viewExtensionsSurface model

                            else
                                viewFullScreenWorkspacePicker model

                        Just _ ->
                            case model.surface of
                                FilesSurface ->
                                    FilesView.viewFilesSurface model

                                GitSurface ->
                                    GitView.viewGitSurface model

                                SpecSurface ->
                                    SpecView.viewSpecSurface model

                                AgentsSurface ->
                                    AgentsView.viewAgentsSurface model

                                ExtensionsSurface ->
                                    ExtensionsView.viewExtensionsSurface model
                    ]
                , if model.workspace /= Nothing then
                    TerminalDock.viewTerminalDock model

                  else
                    text ""
                ]
            ]
        , viewExtStatusBar model
        , FilesView.viewQuickJumpModal model
        , viewWorkspaceModal model
        , viewCommandPaletteModal model
        , viewExtWebviewModal model
        , case model.toast of
            Just t ->
                div [ class "toast-pill", onClick DismissToast ] [ text t ]

            Nothing ->
                text ""
        ]


railButton : Surface -> Surface -> String -> String -> Int -> Bool -> Html Msg
railButton active target labelText hint badgeCount isDanger =
    let
        glyph =
            case target of
                FilesSurface ->
                    "▤"

                GitSurface ->
                    "⎇"

                SpecSurface ->
                    "◈"

                AgentsSurface ->
                    "⌘"

                ExtensionsSurface ->
                    "⊞"
    in
    button
        [ class
            ("rail-btn"
                ++ (if active == target then
                        " active"

                    else
                        ""
                   )
            )
        , onClick (SwitchSurface target)
        , title (labelText ++ " (" ++ hint ++ ")")
        ]
        [ span [ style "font-size" "17px", style "line-height" "1" ] [ text glyph ]
        , span [] [ text labelText ]
        , if badgeCount > 0 then
            span
                [ class
                    ("rail-badge"
                        ++ (if isDanger then
                                " danger"

                            else
                                ""
                           )
                    )
                ]
                [ text (String.fromInt badgeCount) ]

          else
            text ""
        ]


viewFullScreenWorkspacePicker : Model -> Html Msg
viewFullScreenWorkspacePicker model =
    div [ class "agent-launcher-screen" ]
        [ div [ class "agent-launcher-scroll" ]
            [ div [ class "agent-launcher-form", style "max-width" "860px" ]
                [ div []
                    [ h2 [ style "margin" "0 0 6px", style "font-size" "21px" ]
                        [ text "Open a Project Workspace" ]
                    , p [ style "margin" "0", style "font-size" "13px", style "color" "var(--fg-muted)" ]
                        [ text "Pick a repository folder below (or enter a directory path) to explore its files, visualize live Git updates, run CLI coding agents, and read or rework its .spec." ]
                    ]
                , Html.form [ style "display" "flex", style "gap" "8px", onSubmit (SubmitOpenWorkspace model.workspacePathInput) ]
                    [ input
                        [ class "input mono"
                        , style "flex" "1"
                        , style "padding" "8px 11px"
                        , placeholder "/path/to/your/project"
                        , value model.workspacePathInput
                        , onInput UpdateWorkspaceInput
                        ]
                        []
                    , button [ class "btn btn-primary", type_ "submit", disabled (String.trim model.workspacePathInput == "") ]
                        [ text "Open Path" ]
                    ]
                , viewWorkspacePickerBody model
                ]
            ]
        ]


viewWorkspaceModal : Model -> Html Msg
viewWorkspaceModal model =
    if not model.workspaceModalOpen then
        text ""

    else
        div [ class "modal-backdrop", onClick (ToggleWorkspaceModal False) ]
            [ div
                [ class "modal-card"
                , style "width" "min(740px, 94vw)"
                , Html.Events.stopPropagationOn "click" (Decode.succeed ( ToggleWorkspaceModal True, True ))
                ]
                [ Html.form [ class "modal-header", onSubmit (SubmitOpenWorkspace model.workspacePathInput) ]
                    [ input
                        [ class "input mono"
                        , style "flex" "1"
                        , placeholder "/path/to/your/project"
                        , value model.workspacePathInput
                        , onInput UpdateWorkspaceInput
                        , autofocus True
                        ]
                        []
                    , button [ class "btn btn-sm btn-primary", type_ "submit" ] [ text "Open" ]
                    , button [ class "btn btn-sm", type_ "button", onClick (ToggleWorkspaceModal False) ] [ text "Esc" ]
                    ]
                , div [ class "modal-body", style "padding" "10px 14px" ]
                    [ viewWorkspacePickerBody model ]
                ]
            ]


viewWorkspacePickerBody : Model -> Html Msg
viewWorkspacePickerBody model =
    div [ style "display" "flex", style "flex-direction" "column", style "gap" "14px" ]
        [ if List.isEmpty model.recentWorkspaces then
            text ""

          else
            div [ class "entry-card", style "margin-bottom" "0" ]
                [ div [ class "side-title", style "margin-bottom" "6px" ] [ text "Recent workspaces" ]
                , div [ style "display" "flex", style "flex-direction" "column", style "gap" "2px" ]
                    (List.map
                        (\wsPath ->
                            button
                                [ class "quick-row mono"
                                , type_ "button"
                                , onClick (SubmitOpenWorkspace wsPath)
                                ]
                                [ span [] [ text wsPath ]
                                , if Maybe.map .path model.workspace == Just wsPath then
                                    span [ class "badge badge-success" ] [ text "active" ]

                                  else
                                    span [ class "badge" ] [ text "open" ]
                                ]
                        )
                        model.recentWorkspaces
                    )
                ]
        , case model.directoryListing of
            Nothing ->
                div [ class "entry-card", style "margin-bottom" "0" ]
                    [ text "Loading folders…" ]

            Just listing ->
                div [ class "entry-card", style "margin-bottom" "0" ]
                    [ div [ style "display" "flex", style "justify-content" "space-between", style "align-items" "center", style "gap" "8px", style "flex-wrap" "wrap", style "margin-bottom" "8px", style "padding-bottom" "8px", style "border-bottom" "1px solid var(--border-muted)" ]
                        [ div [ style "display" "flex", style "align-items" "center", style "gap" "8px", style "flex-wrap" "wrap" ]
                            [ case listing.parentPath of
                                Just parent ->
                                    button
                                        [ class "btn btn-sm"
                                        , type_ "button"
                                        , onClick (BrowseDirectory (Just parent))
                                        ]
                                        [ text "↑ Up" ]

                                Nothing ->
                                    text ""
                            , span [ class "mono", style "font-size" "12.5px", style "font-weight" "600" ]
                                [ text listing.currentPath ]
                            ]
                        , if listing.canOpenCurrent then
                            button
                                [ class "btn btn-sm btn-primary"
                                , type_ "button"
                                , onClick (SubmitOpenWorkspace listing.currentPath)
                                ]
                                [ text "Open This Folder" ]

                          else
                            span [ style "font-size" "11.5px", style "color" "var(--fg-muted)" ]
                                [ text "Select a project folder below" ]
                        ]
                    , if List.isEmpty listing.entries then
                        div [ style "padding" "10px", style "font-size" "12.5px", style "color" "var(--fg-muted)" ]
                            [ text "No subdirectories found here." ]

                      else
                        div [ style "display" "flex", style "flex-direction" "column", style "gap" "3px", style "max-height" "360px", style "overflow-y" "auto" ]
                            (List.map viewDirectoryBrowserRow listing.entries)
                    ]
        ]


viewDirectoryBrowserRow : DirectoryEntry -> Html Msg
viewDirectoryBrowserRow entry =
    div
        [ class "quick-row"
        , style "display" "flex"
        , style "align-items" "center"
        , style "justify-content" "space-between"
        , style "gap" "8px"
        , style "cursor" "default"
        ]
        [ button
            [ class "link-btn"
            , type_ "button"
            , style "display" "inline-flex"
            , style "align-items" "center"
            , style "gap" "8px"
            , style "text-align" "left"
            , style "flex" "1"
            , style "text-decoration" "none"
            , onClick (BrowseDirectory (Just entry.path))
            , title ("Browse inside " ++ entry.path)
            ]
            [ span [] [ text "📁" ]
            , strong [ class "mono", style "color" "var(--fg)" ] [ text entry.name ]
            , if entry.isGitRepo then
                span [ class "badge badge-accent" ] [ text "git" ]

              else
                text ""
            , if entry.hasSpec then
                span [ class "badge badge-done" ] [ text ".spec" ]

              else
                text ""
            ]
        , button
            [ class
                (if entry.isGitRepo || entry.hasSpec then
                    "btn btn-sm btn-primary"

                 else
                    "btn btn-sm"
                )
            , type_ "button"
            , onClick (SubmitOpenWorkspace entry.path)
            ]
            [ text "Open" ]
        ]



-- COMMAND PALETTE, STATUS BAR & EXTENSION WEBVIEWS
-- Spec: EXT-5, APP-3


type alias PaletteEntry =
    { label : String
    , detail : String
    , msg : Msg
    }


matchingPaletteCommands : Model -> List PaletteEntry
matchingPaletteCommands model =
    let
        builtins =
            [ { label = "Editor: Toggle File Minimap", detail = "Show or hide the right-hand VS Code minimap", msg = ToggleEditorMinimap }
            , { label = "Editor: Format Document", detail = "Shift+Alt+F", msg = FormatActiveFile }
            , { label = "Terminal: Toggle Built-in Terminal Dock", detail = "Ctrl+`", msg = ToggleTerminalDock }
            , { label = "View: Go to Files & Editor", detail = "Ctrl+1", msg = SwitchSurface FilesSurface }
            , { label = "View: Go to Live Git Changes", detail = "Ctrl+2", msg = SwitchSurface GitSurface }
            , { label = "View: Go to Spec Browser", detail = "Ctrl+3", msg = SwitchSurface SpecSurface }
            , { label = "View: Go to CLI Agent Sessions", detail = "Ctrl+4", msg = SwitchSurface AgentsSurface }
            , { label = "View: Go to VS Code Extensions", detail = "Ctrl+5", msg = SwitchSurface ExtensionsSurface }
            , { label = "Extensions: Install Tokyo Night & Spec Companion Starter Pack", detail = "Built-in VS Code extension", msg = InstallStarterExtensionPack }
            , { label = "Extensions: Import from ~/.vscode/extensions", detail = "Import installed VS Code extensions", msg = ImportLocalVsCodeExts }
            , { label = "Extensions: Toggle Extension Host Output Logs", detail = "Extension Host", msg = ToggleExtOutput (not model.extOutputOpen) }
            , { label = "Workspace: Switch or Open Folder…", detail = "Project browser", msg = ToggleWorkspaceModal True }
            ]

        extEntries =
            model.extensionsSnapshot
                |> Maybe.map .commands
                |> Maybe.withDefault []
                |> List.map
                    (\c ->
                        { label =
                            (c.category |> Maybe.map (\cat -> cat ++ ": ") |> Maybe.withDefault "")
                                ++ c.title
                        , detail = c.command
                        , msg = ExecuteExtCommand c.command
                        }
                    )

        q =
            String.toLower (String.trim model.commandPaletteQuery)

        allCmds =
            extEntries ++ builtins
    in
    if q == "" then
        allCmds

    else
        List.filter
            (\item ->
                String.contains q (String.toLower item.label)
                    || String.contains q (String.toLower item.detail)
            )
            allCmds


viewCommandPaletteModal : Model -> Html Msg
viewCommandPaletteModal model =
    if not model.commandPaletteOpen then
        text ""

    else
        let
            matches =
                matchingPaletteCommands model
        in
        div [ class "modal-backdrop", onClick (ToggleCommandPalette False) ]
            [ div
                [ class "modal-card"
                , style "width" "min(680px, 94vw)"
                , Html.Events.stopPropagationOn "click" (Decode.succeed ( ToggleCommandPalette True, True ))
                ]
                [ Html.form [ class "modal-header", onSubmit SubmitCommandPalette ]
                    [ span [ class "mono", style "color" "var(--accent)", style "font-weight" "700" ] [ text ">" ]
                    , input
                        [ class "input"
                        , style "flex" "1"
                        , placeholder "Type a command (Atlas & VS Code Extensions)…"
                        , value model.commandPaletteQuery
                        , onInput UpdateCommandPaletteQuery
                        , autofocus True
                        ]
                        []
                    , button [ class "btn btn-sm", type_ "button", onClick (ToggleCommandPalette False) ] [ text "Esc" ]
                    ]
                , div [ class "modal-body" ]
                    (if List.isEmpty matches then
                        [ div [ style "padding" "18px", style "text-align" "center", style "color" "var(--fg-muted)" ]
                            [ text "No matching commands." ]
                        ]

                     else
                        List.indexedMap
                            (\idx item ->
                                button
                                    [ class
                                        ("quick-row"
                                            ++ (if idx == 0 then
                                                    " active"

                                                else
                                                    ""
                                               )
                                        )
                                    , type_ "button"
                                    , onClick item.msg
                                    ]
                                    [ strong [] [ text item.label ]
                                    , span [ class "mono", style "font-size" "11.5px", style "color" "var(--fg-muted)" ]
                                        [ text item.detail ]
                                    ]
                            )
                            matches
                    )
                ]
            ]


viewExtStatusBar : Model -> Html Msg
viewExtStatusBar model =
    let
        activeExtCount =
            model.extensionsSnapshot
                |> Maybe.map (\s -> List.length (List.filter .activeInHost s.extensions))
                |> Maybe.withDefault 0

        hostRuntime =
            model.extensionsSnapshot
                |> Maybe.andThen .hostRuntime
                |> Maybe.withDefault "idle"
    in
    footer [ class "ext-statusbar" ]
        [ div [ style "display" "flex", style "align-items" "center", style "gap" "8px", style "overflow-x" "auto" ]
            (button
                [ class "ext-status-item"
                , onClick (SwitchSurface ExtensionsSurface)
                , title "Open VS Code Extensions surface (Ctrl+5)"
                ]
                [ text
                    ("⊞ ExtHost ("
                        ++ hostRuntime
                        ++ "): "
                        ++ String.fromInt activeExtCount
                        ++ " active"
                    )
                ]
                :: List.map
                    (\item ->
                        button
                            [ class "ext-status-item"
                            , title item.tooltip
                            , onClick
                                (case item.command of
                                    Just cmd ->
                                        ExecuteExtCommand cmd

                                    Nothing ->
                                        SwitchSurface ExtensionsSurface
                                )
                            ]
                            [ text item.text ]
                    )
                    model.extStatusBar
            )
        , div [ style "display" "flex", style "align-items" "center", style "gap" "8px" ]
            [ button
                [ class "ext-status-item"
                , onClick ToggleEditorMinimap
                ]
                [ text
                    (if model.showMinimap then
                        "Minimap: On"

                     else
                        "Minimap: Off"
                    )
                ]
            , button
                [ class "ext-status-item"
                , onClick (ToggleCommandPalette True)
                ]
                [ text "Ctrl+Shift+P" ]
            ]
        ]


viewExtWebviewModal : Model -> Html Msg
viewExtWebviewModal model =
    case model.extWebview of
        Nothing ->
            text ""

        Just panel ->
            div [ class "modal-backdrop", onClick CloseExtWebview ]
                [ div
                    [ class "modal-card"
                    , style "width" "min(860px, 94vw)"
                    , style "height" "min(620px, 84vh)"
                    , Html.Events.stopPropagationOn "click" (Decode.succeed ( UpdateCommandPaletteQuery model.commandPaletteQuery, True ))
                    ]
                    [ div [ class "modal-header", style "justify-content" "space-between" ]
                        [ strong [] [ text panel.title ]
                        , button [ class "btn btn-sm", onClick CloseExtWebview ] [ text "Close" ]
                        ]
                    , iframe
                        [ attribute "sandbox" "allow-scripts"
                        , attribute "srcdoc" panel.html
                        , style "flex" "1"
                        , style "width" "100%"
                        , style "border" "none"
                        , style "background" "#ffffff"
                        ]
                        []
                    ]
                ]
