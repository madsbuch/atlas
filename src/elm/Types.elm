module Types exposing (..)

-- Core Elm domain types and TEA messages for Atlas.
-- Spec: APP-1, APP-2, APP-4, APP-5, FIL-1, FIL-4, FIL-10, FIL-11, GIT-2, GIT-5, charter.SPC-1, charter.SPC-2, charter.CHG-1, charter.RWK-1, AGT-1, AGT-3, EXT-1, EXT-2, EXT-5, TRM-1

import Dict exposing (Dict)
import Json.Decode as Decode
import Json.Encode as Encode
import Set exposing (Set)


type Surface
    = FilesSurface
    | GitSurface
    | SpecSurface
    | AgentsSurface
    | ExtensionsSurface


type alias Flags =
    { isTauri : Bool
    , isDev : Bool
    }


type alias WorkspaceSummary =
    { path : String
    , name : String
    , isGitRepo : Bool
    , hasSpec : Bool
    }


type alias BootstrapPayload =
    { workspace : Maybe WorkspaceSummary
    , recentWorkspaces : List String
    , theme : String
    , isDev : Bool
    }


type alias DirectoryEntry =
    { name : String
    , path : String
    , isGitRepo : Bool
    , hasSpec : Bool
    }


type alias DirectoryListing =
    { currentPath : String
    , parentPath : Maybe String
    , canOpenCurrent : Bool
    , entries : List DirectoryEntry
    }



-- FILES & EDITOR


type alias FileTreeNode =
    { name : String
    , path : String
    , isDir : Bool
    , gitStatus : Maybe String
    , hasChanges : Bool
    , ignored : Bool
    , sizeBytes : Int
    , children : FileTreeChildren
    }


type FileTreeChildren
    = FileTreeChildren (List FileTreeNode)


type alias FlatFileEntry =
    { path : String
    , name : String
    , gitStatus : Maybe String
    , ignored : Bool
    , sizeBytes : Int
    }


type alias FileTreePayload =
    { rootName : String
    , includeIgnored : Bool
    , totalFiles : Int
    , tree : List FileTreeNode
    , flatFiles : List FlatFileEntry
    }


type alias GutterMarker =
    { line : Int
    , kind : String
    }


type alias OpenedFilePayload =
    { path : String
    , name : String
    , language : String
    , sizeBytes : Int
    , editable : Bool
    , uneditableReason : Maybe String
    , isImage : Bool
    , imageMime : Maybe String
    , imageDataUrl : Maybe String
    , content : String
    , diskVersion : String
    , gutter : List GutterMarker
    }


type alias EditorBuffer =
    { path : String
    , name : String
    , language : String
    , sizeBytes : Int
    , editable : Bool
    , uneditableReason : Maybe String
    , isImage : Bool
    , imageMime : Maybe String
    , imageDataUrl : Maybe String
    , viewSvgSource : Bool
    , imageZoom : Int
    , imageBackdrop : String
    , imageDimensions : Maybe ( Int, Int )
    , savedContent : String
    , currentContent : String
    , dirty : Bool
    , diskVersion : String
    , diskConflict : Maybe OpenedFilePayload
    , gutter : List GutterMarker
    , revision : Int
    , cursorLine : Int
    , cursorCol : Int
    , jumpToLine : Int
    }


type alias EditorDiagnostic =
    { line : Int
    , col : Int
    , endLine : Int
    , endCol : Int
    , message : String
    , severity : String
    , source : String
    }


-- VS CODE EXTENSIONS


type ExtensionsTab
    = InstalledExtensionsTab
    | MarketplaceExtensionsTab


type alias ExtTheme =
    { id : String
    , label : String
    , extensionId : String
    , isDark : Bool
    }


type alias ExtCommand =
    { command : String
    , title : String
    , category : Maybe String
    , extensionId : String
    }


type alias ExtSetting =
    { key : String
    , title : String
    , description : String
    , valueType : String
    , defaultDisplay : String
    , currentDisplay : String
    , boolValue : Bool
    , enumValues : List String
    , extensionId : String
    }


type alias InstalledExtension =
    { id : String
    , publisher : String
    , name : String
    , displayName : String
    , version : String
    , description : String
    , enabled : Bool
    , hasRuntime : Bool
    , activeInHost : Bool
    , activationError : Maybe String
    , installPath : String
    , iconDataUrl : Maybe String
    , categories : List String
    , themes : List ExtTheme
    , commands : List ExtCommand
    , settings : List ExtSetting
    , snippetsCount : Int
    }


type alias ExtensionsSnapshot =
    { extensions : List InstalledExtension
    , themes : List ExtTheme
    , commands : List ExtCommand
    , hostRuntime : Maybe String
    }


type alias MarketplaceExtension =
    { id : String
    , namespace : String
    , name : String
    , displayName : String
    , version : String
    , description : String
    , downloadCount : Int
    , iconUrl : Maybe String
    , downloadUrl : Maybe String
    }


type alias ExtStatusBarItem =
    { id : String
    , text : String
    , tooltip : String
    , command : Maybe String
    }


type alias ExtWebviewPanel =
    { id : String
    , title : String
    , html : String
    }



-- GIT


type alias CommitSummary =
    { hash : String
    , shortHash : String
    , subject : String
    , author : String
    , relativeTime : String
    }


type alias ChangedFileSummary =
    { path : String
    , oldPath : Maybe String
    , folder : String
    , status : String
    , staged : Bool
    , unstaged : Bool
    , additions : Int
    , deletions : Int
    , isSpec : Bool
    , isBinary : Bool
    }


type alias FolderChangeSummary =
    { folder : String
    , fileCount : Int
    , additions : Int
    , deletions : Int
    }


type alias WordSegment =
    { text : String
    , changed : Bool
    }


type alias DiffLine =
    { kind : String
    , text : String
    , oldNo : Maybe Int
    , newNo : Maybe Int
    , segments : List WordSegment
    }


type alias SplitRow =
    { left : Maybe Int
    , right : Maybe Int
    }


type alias Hunk =
    { header : String
    , oldStart : Int
    , oldCount : Int
    , newStart : Int
    , newCount : Int
    , section : String
    , lines : List DiffLine
    , splitRows : List SplitRow
    }


type alias GitOverview =
    { isRepo : Bool
    , branch : String
    , headShort : String
    , upstream : Maybe String
    , ahead : Int
    , behind : Int
    , mode : String
    , target : String
    , compareLabel : String
    , branches : List String
    , recentCommits : List CommitSummary
    , files : List ChangedFileSummary
    , folders : List FolderChangeSummary
    , totalAdditions : Int
    , totalDeletions : Int
    , specDiff : Maybe SpecDiff
    }


type alias FileDiff =
    { path : String
    , oldPath : Maybe String
    , status : String
    , additions : Int
    , deletions : Int
    , isBinary : Bool
    , isSpec : Bool
    , hunks : List Hunk
    , specItemChange : Maybe ItemChange
    }


type DiffLayout
    = UnifiedDiff
    | SplitDiff



-- AGENT SESSIONS & BUILT-IN TERMINAL


type alias AgentCliPreset =
    { id : String
    , name : String
    , command : String
    , description : String
    , installed : Bool
    , resolvedPath : Maybe String
    }


type alias PtySession =
    { id : String
    , kind : String
    , title : String
    , cliId : String
    , command : String
    , workspace : String
    , cwd : String
    , worktreeBranch : Maybe String
    , running : Bool
    , exitCode : Maybe Int
    }


type alias PtyExitNotice =
    { sessionId : String
    , exitCode : Maybe Int
    }



-- SPEC


type alias SpecDeprecation =
    { reason : String
    , replacedBy : List String
    }


type alias SpecRequirementVersion =
    { version : Int
    , text : String
    , level : Maybe String
    , reason : String
    , date : Maybe String
    }


type alias SpecRequirement =
    { id : String
    , text : String
    , level : Maybe String
    , version : Maybe Int
    , history : List SpecRequirementVersion
    , dependsOn : List String
    , related : List String
    , deprecation : Maybe SpecDeprecation
    }


type alias SpecStory =
    { id : String
    , asWho : Maybe String
    , want : Maybe String
    , soThat : Maybe String
    , text : Maybe String
    , requirements : List String
    , related : List String
    , deprecation : Maybe SpecDeprecation
    }


formatStorySentence : SpecStory -> String
formatStorySentence st =
    case st.text of
        Just direct ->
            direct

        Nothing ->
            "As "
                ++ Maybe.withDefault "" st.asWho
                ++ ", I want "
                ++ Maybe.withDefault "" st.want
                ++ (case st.soThat of
                        Just why ->
                            ", so that " ++ why ++ "."

                        Nothing ->
                            "."
                   )


type alias SpecValueChange =
    { rawValue : Encode.Value
    , displayValue : String
    , rawDark : Maybe Encode.Value
    , dark : Maybe String
    , darkList : List String
    , reason : String
    , date : Maybe String
    }


type alias SpecValue =
    { id : String
    , valueType : String
    , rawValue : Encode.Value
    , displayValue : String
    , listItems : List String
    , rawDark : Maybe Encode.Value
    , dark : Maybe String
    , darkList : List String
    , unit : Maybe String
    , description : Maybe String
    , related : List String
    , deprecation : Maybe SpecDeprecation
    , history : List SpecValueChange
    }


type alias SpecFigure =
    { id : Maybe String
    , src : String
    , alt : Maybe String
    , caption : Maybe String
    , dependsOn : List String
    , related : List String
    , deprecation : Maybe SpecDeprecation
    }


type alias SpecLightboxState =
    { figure : SpecFigure
    , gallery : List SpecFigure
    , zoom : Int
    }


type alias SpecShared =
    { id : String
    , logo : Maybe String
    }


type alias SpecGroundwork =
    { text : String
    , ways : List String
    }


type alias SpecImportValue =
    { id : String
    , rawValue : Encode.Value
    , displayValue : String
    , rawDark : Maybe Encode.Value
    , dark : Maybe String
    , reason : String
    }


type alias SpecImportWaiver =
    { ref : String
    , reason : String
    }


type alias SpecImport =
    { id : String
    , at : String
    , from : String
    , commit : String
    , tree : String
    , order : Maybe Float
    , values : List SpecImportValue
    , waived : List SpecImportWaiver
    }


type alias SpecItem =
    { schema : Maybe String
    , title : String
    , summary : Maybe String
    , deprecation : Maybe SpecDeprecation
    , order : Maybe Float
    , layout : Maybe String
    , description : Maybe String
    , stories : List SpecStory
    , requirements : List SpecRequirement
    , values : List SpecValue
    , figures : List SpecFigure
    , dependsOn : List String
    , related : List String
    , imports : List SpecImport
    , shared : Maybe SpecShared
    , groundwork : List SpecGroundwork
    }


type alias SpecNode =
    { id : String
    , name : String
    , title : String
    , file : Maybe String
    , error : Maybe String
    , item : Maybe SpecItem
    , children : List String
    , parent : Maybe String
    , isReworked : Bool
    }


type alias SpecProblem =
    { file : String
    , message : String
    }


type alias SpecCounts =
    { items : Int
    , requirements : Int
    , deprecated : Int
    , stories : Int
    , values : Int
    , figures : Int
    }


type alias LoadedSpec =
    { hasSpec : Bool
    , source : String
    , reworkActive : Bool
    , reworkedIds : List String
    , nodes : Dict String SpecNode
    , rootChildrenShared : List String
    , rootChildrenOwn : List String
    , relations : Dict String (List String)
    , assets : Dict String String
    , problems : List SpecProblem
    , counts : SpecCounts
    }



-- SPEC DIFF & REWORK


type alias InlinePart =
    { text : String
    , kind : String
    }


type alias FieldChange =
    { field : String
    , before : Maybe String
    , after : Maybe String
    , inline : Maybe (List InlinePart)
    }


type VersionChange
    = VersionBumped { from : Int, to : Int, reason : Maybe String }
    | VersionSame { at : Int }


type alias RequirementMove =
    { from : Maybe String
    , to : Maybe String
    }


type alias RequirementChange =
    { id : String
    , kind : String
    , before : Maybe SpecRequirement
    , after : Maybe SpecRequirement
    , inlineText : Maybe (List InlinePart)
    , weakened : Maybe String
    , version : Maybe VersionChange
    , moved : Maybe RequirementMove
    }


type alias StoryChange =
    { id : String
    , kind : String
    , before : Maybe SpecStory
    , after : Maybe SpecStory
    , inlineText : Maybe (List InlinePart)
    , weakened : Maybe String
    }


type alias ValueChange =
    { id : String
    , kind : String
    , before : Maybe SpecValue
    , after : Maybe SpecValue
    , reason : Maybe String
    , unexplained : Bool
    , weakened : Maybe String
    }


type alias FigureChange =
    { id : Maybe String
    , src : String
    , kind : String
    , before : Maybe SpecFigure
    , after : Maybe SpecFigure
    , weakened : Maybe String
    }


type alias ItemChange =
    { id : String
    , title : String
    , file : Maybe String
    , kind : String
    , movedFrom : Maybe String
    , weakened : Maybe String
    , fields : List FieldChange
    , stories : List StoryChange
    , requirements : List RequirementChange
    , values : List ValueChange
    , figures : List FigureChange
    , unchangedRequirements : List SpecRequirement
    }


type alias KindCounts =
    { added : Int
    , changed : Int
    , moved : Int
    , removed : Int
    }


type alias SpecDiffCounts =
    { items : KindCounts
    , requirements : KindCounts
    , stories : KindCounts
    , values : KindCounts
    , weakened : Int
    }


type alias WeakenedNotice =
    { itemId : String
    , itemTitle : String
    , entryId : Maybe String
    , message : String
    }


type alias SpecDiff =
    { baseLabel : String
    , targetLabel : String
    , items : List ItemChange
    , counts : SpecDiffCounts
    , weakenedNotices : List WeakenedNotice
    }


type alias ToReconcileEntry =
    { key : String
    , kind : String
    , label : String
    , nodeId : String
    , text : String
    , because : List String
    }


type alias ReworkReview =
    { diff : SpecDiff
    , reconcile : List ToReconcileEntry
    , handoverPrompt : String
    , changedFiles : List String
    }


type SpecSubView
    = SpecBrowseView
    | SpecCompareView


type SpecFindTab
    = FindAll
    | FindRequirements
    | FindStories
    | FindValues
    | FindFigures
    | FindDeprecated


type SpecDiffFilter
    = DiffFilterAll
    | DiffFilterAdded
    | DiffFilterChanged
    | DiffFilterMoved
    | DiffFilterRemoved
    | DiffFilterWeakened


type ReworkForm
    = NoReworkForm
    | EditPartForm
        { itemId : String
        , title : String
        , summary : String
        , layout : String
        , description : String
        , deprecated : Bool
        , deprecationReason : String
        , dependsOnText : String
        , relatedText : String
        }
    | AddPartForm
        { parentId : String
        , slug : String
        , title : String
        , summary : String
        , layout : String
        , description : String
        }
    | AddRequirementForm
        { itemId : String
        , reqId : String
        , text : String
        , level : String
        , dependsOnText : String
        }
    | ReviseRequirementForm
        { itemId : String
        , original : SpecRequirement
        , text : String
        , level : String
        , meaningChanged : Bool
        , reason : String
        , dependsOnText : String
        , relatedText : String
        }
    | DeprecateRequirementForm
        { itemId : String
        , original : SpecRequirement
        , reason : String
        , replacedByText : String
        }
    | AddStoryForm
        { itemId : String
        , storyId : String
        , isDirectIntent : Bool
        , directText : String
        , asWho : String
        , want : String
        , soThat : String
        , requirementsText : String
        , relatedText : String
        }
    | ReviseStoryForm
        { itemId : String
        , original : SpecStory
        , isDirectIntent : Bool
        , directText : String
        , asWho : String
        , want : String
        , soThat : String
        , requirementsText : String
        , relatedText : String
        }
    | DeprecateStoryForm
        { itemId : String
        , original : SpecStory
        , reason : String
        }
    | AddValueForm
        { itemId : String
        , valId : String
        , valueType : String
        , valueText : String
        , dark : String
        , unit : String
        , description : String
        }
    | ReviseValueForm
        { itemId : String
        , original : SpecValue
        , valueText : String
        , dark : String
        , unit : String
        , description : String
        , reason : String
        }
    | DeprecateValueForm
        { itemId : String
        , original : SpecValue
        , reason : String
        }
    | AddFigureForm
        { itemId : String
        , figId : String
        , src : String
        , alt : String
        , caption : String
        , dependsOnText : String
        , relatedText : String
        }
    | ReviseFigureForm
        { itemId : String
        , originalSrc : String
        , original : SpecFigure
        , figId : String
        , src : String
        , alt : String
        , caption : String
        , dependsOnText : String
        , relatedText : String
        }
    | DeprecateFigureForm
        { itemId : String
        , originalSrc : String
        , original : SpecFigure
        , reason : String
        , replacedByText : String
        }
    | ReviewReworkModal
        { note : String
        , review : Maybe ReworkReview
        , loading : Bool
        }


type alias Model =
    { isTauri : Bool
    , isDev : Bool
    , surface : Surface
    , workspace : Maybe WorkspaceSummary
    , recentWorkspaces : List String
    , theme : String
    , workspaceModalOpen : Bool
    , workspacePathInput : String
    , directoryListing : Maybe DirectoryListing
    , quickJumpOpen : Bool
    , quickJumpQuery : String
    , errorBanner : Maybe String
    , toast : Maybe String

    -- Files surface
    , fileTree : Maybe FileTreePayload
    , includeIgnored : Bool
    , fileFilter : String
    , expandedDirs : Set String
    , newFileOpen : Bool
    , newFilePathInput : String
    , activeBuffer : Maybe EditorBuffer
    , showMinimap : Bool
    , pendingCheckOnDiskChange : Bool
    , pendingJumpLine : Int

    -- Git surface
    , gitOverview : Maybe GitOverview
    , gitMode : String
    , gitTarget : String
    , selectedGitFile : Maybe String
    , selectedGitDiff : Maybe FileDiff
    , gitShowSpecOverview : Bool
    , gitRawSpecJson : Bool
    , diffLayout : DiffLayout
    , gitSpecFilter : SpecDiffFilter
    , expandedUnchangedReqs : Set String
    , lastWatchPulse : Maybe String

    -- Spec surface
    , loadedSpec : Maybe LoadedSpec
    , specSource : String
    , specSubView : SpecSubView
    , specOutlineOpen : Bool
    , selectedSpecNode : String
    , highlightedEntryId : Maybe String
    , specSearchQuery : String
    , specFindTab : SpecFindTab
    , expandedHistories : Set String
    , showDeprecatedEntries : Bool
    , specCompareBase : String
    , specCompareTarget : String
    , specComparison : Maybe SpecDiff
    , specCompareFilter : SpecDiffFilter
    , specLightbox : Maybe SpecLightboxState
    , reworkForm : ReworkForm

    -- Agent sessions & built-in Terminal dock
    , agentClis : List AgentCliPreset
    , ptySessions : List PtySession
    , selectedAgentId : Maybe String
    , newAgentOpen : Bool
    , newAgentCliId : String
    , newAgentCommand : String
    , newAgentTitle : String
    , newAgentUseWorktree : Bool
    , newAgentWorktreeBranch : String
    , newAgentInitialPrompt : String
    , agentQuickPrompt : String
    , terminalDockOpen : Bool
    , activeTerminalId : Maybe String

    -- VS Code extensions & Command Palette
    , extensionsSnapshot : Maybe ExtensionsSnapshot
    , extensionsTab : ExtensionsTab
    , selectedExtensionId : Maybe String
    , marketplaceQuery : String
    , marketplaceResults : List MarketplaceExtension
    , marketplaceLoading : Bool
    , vsixInstallOpen : Bool
    , vsixPathInput : String
    , extDiagnostics : Dict String (List EditorDiagnostic)
    , extStatusBar : List ExtStatusBarItem
    , extOutputLines : List String
    , extOutputOpen : Bool
    , extWebview : Maybe ExtWebviewPanel
    , commandPaletteOpen : Bool
    , commandPaletteQuery : String
    }


type Msg
    = InboundPort Decode.Value
    | SwitchSurface Surface
    | SetTheme String
    | DismissError
    | DismissToast
    | ToggleWorkspaceModal Bool
    | UpdateWorkspaceInput String
    | SubmitOpenWorkspace String
    | BrowseDirectory (Maybe String)
    | ToggleQuickJump Bool
    | UpdateQuickJumpQuery String
    | QuickJumpSubmit
    | RefreshWorkspace
      -- Files
    | ToggleFolder String
    | ToggleIncludeIgnored
    | UpdateFileFilter String
    | SubmitFileFilter
    | OpenFile String Int
    | ToggleNewFileForm Bool
    | UpdateNewFilePath String
    | SubmitCreateFile
    | EditorChanged { value : String, line : Int, col : Int }
    | EditorCursorMoved { line : Int, col : Int }
    | SaveActiveFile
    | ReloadFromDiskConflict
    | OverwriteDiskConflict
    | ToggleEditorMinimap
    | FormatActiveFile
    | EditorGoToDefinition { path : String, line : Int }
    | SetImageZoom Int
    | SetImageBackdrop String
    | ImageLoadedDimensions Int Int
    | ToggleSvgSourceView
      -- Git
    | SetGitMode String String
    | SelectGitBranchTarget String
    | SelectGitCommit String
    | SelectGitFile String
    | SelectGitSpecOverview
    | ToggleGitRawSpecJson
    | SetDiffLayout DiffLayout
    | SetGitSpecFilter SpecDiffFilter
    | ToggleUnchangedReqs String
    | JumpFromGitToEditor String Int
    | JumpFromGitToSpec String (Maybe String)
      -- Spec
    | SetSpecSource String
    | SetSpecSubView SpecSubView
    | ToggleSpecOutline
    | SelectSpecNode String (Maybe String)
    | UpdateSpecSearch String
    | SubmitSpecSearch
    | SetSpecFindTab SpecFindTab
    | ToggleRequirementHistory String
    | ToggleDeprecatedSection
    | SetSpecCompareBase String
    | SetSpecCompareTarget String
    | RunSpecComparison
    | SetSpecCompareFilter SpecDiffFilter
    | OpenSpecLightbox SpecFigure (List SpecFigure)
    | CloseSpecLightbox
    | StepSpecLightbox Int
    | SetSpecLightboxZoom Int
      -- Spec Rework
    | ToggleReworkMode Bool
    | RevertReworkItem String
    | DiscardAllRework
    | OpenEditPartForm String SpecItem
    | OpenAddPartForm String
    | OpenAddRequirementForm String
    | OpenReviseRequirementForm String SpecRequirement
    | OpenDeprecateRequirementForm String SpecRequirement
    | OpenAddStoryForm String
    | OpenReviseStoryForm String SpecStory
    | OpenDeprecateStoryForm String SpecStory
    | OpenAddValueForm String
    | OpenReviseValueForm String SpecValue
    | OpenDeprecateValueForm String SpecValue
    | OpenAddFigureForm String
    | OpenReviseFigureForm String SpecFigure
    | OpenDeprecateFigureForm String SpecFigure
    | UpdateReworkForm ReworkForm
    | CancelReworkForm
    | SubmitReworkForm
    | OpenReworkReviewModal
    | UpdateReworkReviewNote String
    | RefreshReworkReview
    | ApplyReworkToDisk
      -- Agents & Built-in Terminal
    | ToggleTerminalDock
    | SpawnShellTab
    | SelectTerminalTab String
    | ClearTerminal String
    | StopPtySession String
    | ClosePtySession String
    | RestartAgentSession PtySession
    | SelectAgentSession String
    | ToggleNewAgentForm Bool
    | SelectNewAgentCli String
    | UpdateNewAgentCommand String
    | UpdateNewAgentTitle String
    | ToggleNewAgentWorktree Bool
    | UpdateNewAgentWorktreeBranch String
    | UpdateNewAgentInitialPrompt String
    | SubmitSpawnAgent
    | UpdateAgentQuickPrompt String
    | SubmitAgentQuickPrompt String
    | RequestSpecAgentTask String
    | DispatchTaskToAgent String String
    | SendPromptToActiveAgent String
    | PrepareNewAgentWithPrompt String String
      -- VS Code Extensions & Command Palette
    | SetExtensionsTab ExtensionsTab
    | SelectExtension String
    | UpdateMarketplaceQuery String
    | SubmitMarketplaceSearch
    | InstallMarketplaceExt MarketplaceExtension
    | InstallStarterExtensionPack
    | ImportLocalVsCodeExts
    | ToggleVsixPathForm Bool
    | UpdateVsixPathInput String
    | SubmitInstallVsixPath
    | ToggleExtensionEnabled String Bool
    | UninstallExtension String
    | UpdateExtSettingBool String Bool
    | UpdateExtSettingString String String
    | ExecuteExtCommand String
    | ToggleExtOutput Bool
    | CloseExtWebview
    | ToggleCommandPalette Bool
    | UpdateCommandPaletteQuery String
    | SubmitCommandPalette
