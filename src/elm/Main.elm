module Main exposing (main)

-- Atlas Elm root application: workspace shell, primary navigation rail,
-- keyboard shortcuts, live watcher updates, CLI agent sessions, built-in
-- terminal dock, and surface coordination.
-- Spec: APP-1, APP-2, APP-3, APP-4, FIL-7, FIL-8, GIT-1, SRW-2, SRW-3, AGT-1, AGT-3, AGT-4, AGT-5, AGT-6, TRM-1, TRM-2, TRM-3, ENG-1, ENG-2, DEV-4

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
      }
    , Cmd.batch
        [ Ports.sendCmd "get_bootstrap" []
        , Ports.sendCmd "list_agent_clis" []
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
            openFileCmd { model | quickJumpOpen = False, surface = FilesSurface } path jumpLine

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
            ( { model | specSource = src, reworkForm = NoReworkForm }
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

        SelectSpecNode nodeId entryOpt ->
            ( { model
                | specSubView = SpecBrowseView
                , selectedSpecNode = nodeId
                , highlightedEntryId = entryOpt
                , reworkForm = NoReworkForm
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
                        , description = Maybe.withDefault "" item.description
                        , deprecated = item.deprecation /= Nothing
                        , deprecationReason = item.deprecation |> Maybe.map .reason |> Maybe.withDefault ""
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
                        , asWho = ""
                        , want = ""
                        , soThat = ""
                        , requirementsText = ""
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
                        , asWho = st.asWho
                        , want = st.want
                        , soThat = Maybe.withDefault "" st.soThat
                        , requirementsText = String.join ", " st.requirements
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

        "toggleTerminal" ->
            update ToggleTerminalDock model

        "quickJump" ->
            ( { model | quickJumpOpen = not model.quickJumpOpen, quickJumpQuery = "" }, Cmd.none )

        "saveFile" ->
            update SaveActiveFile model

        "refresh" ->
            update RefreshWorkspace model

        "escape" ->
            if model.quickJumpOpen then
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
-- Spec: SRW-2, SRW-3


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
                                , description = nonEmptyMaybe f.description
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
                            , description = nonEmptyMaybe f.description
                            , stories = []
                            , requirements = []
                            , values = []
                            , figures = []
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
                            { id = String.trim f.storyId
                            , asWho = String.trim f.asWho
                            , want = String.trim f.want
                            , soThat = nonEmptyMaybe f.soThat
                            , requirements = parseHashRefList f.requirementsText
                            , related = []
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
                            { orig
                                | asWho = String.trim f.asWho
                                , want = String.trim f.want
                                , soThat = nonEmptyMaybe f.soThat
                                , requirements = parseHashRefList f.requirementsText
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

                        added =
                            { id = String.trim f.valId
                            , valueType = f.valueType
                            , rawValue = rawVal
                            , displayValue = disp
                            , listItems = listItems
                            , dark =
                                if f.valueType == "color" then
                                    nonEmptyMaybe f.dark

                                else
                                    Nothing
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

                        nextDark =
                            if orig.valueType == "color" then
                                nonEmptyMaybe f.dark

                            else
                                Nothing

                        valChanged =
                            disp /= orig.displayValue || nextDark /= orig.dark

                        nextHist =
                            if valChanged && String.trim f.reason /= "" then
                                orig.history
                                    ++ [ { rawValue = orig.rawValue
                                         , displayValue = orig.displayValue
                                         , dark = orig.dark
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
                                , dark = nextDark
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

        _ ->
            ( Encode.string trimmed, trimmed, [] )


emptySpecItem : String -> SpecItem
emptySpecItem titleText =
    { schema = Nothing
    , title = titleText
    , summary = Nothing
    , deprecation = Nothing
    , order = Nothing
    , description = Nothing
    , stories = []
    , requirements = []
    , values = []
    , figures = []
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
                    , title "Theme"
                    ]
                    [ option [ value "system" ] [ text "Theme: System" ]
                    , option [ value "light" ] [ text "Theme: Light" ]
                    , option [ value "dark" ] [ text "Theme: Dark" ]
                    ]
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
                , div [ class "rail-spacer" ] []
                ]
            , div [ class "surface-column" ]
                [ main_ [ class "surface-host" ]
                    [ case model.workspace of
                        Nothing ->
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
                    ]
                , if model.workspace /= Nothing then
                    TerminalDock.viewTerminalDock model

                  else
                    text ""
                ]
            ]
        , FilesView.viewQuickJumpModal model
        , viewWorkspaceModal model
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
