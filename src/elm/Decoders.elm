module Decoders exposing
    ( InboundEnvelope
    , agentCliListDecoder
    , bootstrapDecoder
    , directoryListingDecoder
    , encodeDiagnostics
    , encodeGutterMarkers
    , encodeSpecItem
    , envelopeDecoder
    , extDiagnosticsEventDecoder
    , extEventNameDecoder
    , extMessageEventDecoder
    , extOutputEventDecoder
    , extStatusBarEventDecoder
    , extWebviewEventDecoder
    , extensionsSnapshotDecoder
    , fileDiffDecoder
    , fileTreeDecoder
    , gitOverviewDecoder
    , loadedSpecDecoder
    , marketplaceListDecoder
    , openedFileDecoder
    , ptyExitDecoder
    , ptySessionDecoder
    , ptySessionListDecoder
    , repoUpdatedPathsDecoder
    , reworkReviewDecoder
    , specDiffDecoder
    , specTaskPreparedDecoder
    )

-- Explicit JSON decoders and encoders at the Elm <-> Rust port boundary.
-- Spec: ENG-2

import Dict exposing (Dict)
import Json.Decode as Decode exposing (Decoder)
import Json.Encode as Encode
import Types exposing (..)


type alias InboundEnvelope =
    { tag : String
    , ok : Bool
    , data : Decode.Value
    , error : Maybe String
    }


envelopeDecoder : Decoder InboundEnvelope
envelopeDecoder =
    Decode.map4 InboundEnvelope
        (Decode.field "tag" Decode.string)
        (Decode.field "ok" Decode.bool)
        (Decode.oneOf [ Decode.field "data" Decode.value, Decode.succeed Encode.null ])
        (Decode.oneOf [ Decode.field "error" (Decode.nullable Decode.string), Decode.succeed Nothing ])


optField : String -> Decoder a -> Decoder (Maybe a)
optField key dec =
    Decode.oneOf
        [ Decode.field key (Decode.nullable dec)
        , Decode.succeed Nothing
        ]


listField : String -> Decoder a -> Decoder (List a)
listField key dec =
    Decode.oneOf
        [ Decode.field key (Decode.list dec)
        , Decode.succeed []
        ]



-- WORKSPACE


workspaceSummaryDecoder : Decoder WorkspaceSummary
workspaceSummaryDecoder =
    Decode.map4 WorkspaceSummary
        (Decode.field "path" Decode.string)
        (Decode.field "name" Decode.string)
        (Decode.field "isGitRepo" Decode.bool)
        (Decode.field "hasSpec" Decode.bool)


bootstrapDecoder : Decoder BootstrapPayload
bootstrapDecoder =
    Decode.map4 BootstrapPayload
        (optField "workspace" workspaceSummaryDecoder)
        (listField "recentWorkspaces" Decode.string)
        (Decode.field "theme" Decode.string)
        (Decode.oneOf [ Decode.field "isDev" Decode.bool, Decode.succeed False ])


directoryEntryDecoder : Decoder DirectoryEntry
directoryEntryDecoder =
    Decode.map4 DirectoryEntry
        (Decode.field "name" Decode.string)
        (Decode.field "path" Decode.string)
        (Decode.field "isGitRepo" Decode.bool)
        (Decode.field "hasSpec" Decode.bool)


directoryListingDecoder : Decoder DirectoryListing
directoryListingDecoder =
    Decode.map4 DirectoryListing
        (Decode.field "currentPath" Decode.string)
        (optField "parentPath" Decode.string)
        (Decode.field "canOpenCurrent" Decode.bool)
        (listField "entries" directoryEntryDecoder)


repoUpdatedPathsDecoder : Decoder (List String)
repoUpdatedPathsDecoder =
    listField "paths" Decode.string


agentCliPresetDecoder : Decoder AgentCliPreset
agentCliPresetDecoder =
    Decode.map6 AgentCliPreset
        (Decode.field "id" Decode.string)
        (Decode.field "name" Decode.string)
        (Decode.field "command" Decode.string)
        (Decode.field "description" Decode.string)
        (Decode.field "installed" Decode.bool)
        (optField "resolvedPath" Decode.string)


agentCliListDecoder : Decoder (List AgentCliPreset)
agentCliListDecoder =
    Decode.list agentCliPresetDecoder


ptySessionDecoder : Decoder PtySession
ptySessionDecoder =
    Decode.succeed PtySession
        |> andMap (Decode.field "id" Decode.string)
        |> andMap (Decode.field "kind" Decode.string)
        |> andMap (Decode.field "title" Decode.string)
        |> andMap (Decode.field "cliId" Decode.string)
        |> andMap (Decode.field "command" Decode.string)
        |> andMap (Decode.field "workspace" Decode.string)
        |> andMap (Decode.field "cwd" Decode.string)
        |> andMap (optField "worktreeBranch" Decode.string)
        |> andMap (Decode.field "running" Decode.bool)
        |> andMap (optField "exitCode" Decode.int)


ptySessionListDecoder : Decoder (List PtySession)
ptySessionListDecoder =
    Decode.list ptySessionDecoder


ptyExitDecoder : Decoder PtyExitNotice
ptyExitDecoder =
    Decode.map2 PtyExitNotice
        (Decode.field "sessionId" Decode.string)
        (optField "exitCode" Decode.int)



-- FILES


fileTreeNodeDecoder : Decoder FileTreeNode
fileTreeNodeDecoder =
    Decode.map8 FileTreeNode
        (Decode.field "name" Decode.string)
        (Decode.field "path" Decode.string)
        (Decode.field "isDir" Decode.bool)
        (optField "gitStatus" Decode.string)
        (Decode.field "hasChanges" Decode.bool)
        (Decode.field "ignored" Decode.bool)
        (Decode.field "sizeBytes" Decode.int)
        (Decode.map FileTreeChildren
            (Decode.field "children" (Decode.list (Decode.lazy (\_ -> fileTreeNodeDecoder))))
        )


flatFileDecoder : Decoder FlatFileEntry
flatFileDecoder =
    Decode.map5 FlatFileEntry
        (Decode.field "path" Decode.string)
        (Decode.field "name" Decode.string)
        (optField "gitStatus" Decode.string)
        (Decode.field "ignored" Decode.bool)
        (Decode.field "sizeBytes" Decode.int)


fileTreeDecoder : Decoder FileTreePayload
fileTreeDecoder =
    Decode.map5 FileTreePayload
        (Decode.field "rootName" Decode.string)
        (Decode.field "includeIgnored" Decode.bool)
        (Decode.field "totalFiles" Decode.int)
        (Decode.field "tree" (Decode.list fileTreeNodeDecoder))
        (Decode.field "flatFiles" (Decode.list flatFileDecoder))


gutterMarkerDecoder : Decoder GutterMarker
gutterMarkerDecoder =
    Decode.map2 GutterMarker
        (Decode.field "line" Decode.int)
        (Decode.field "kind" Decode.string)


encodeGutterMarkers : List GutterMarker -> Encode.Value
encodeGutterMarkers markers =
    Encode.list
        (\m ->
            Encode.object
                [ ( "line", Encode.int m.line )
                , ( "kind", Encode.string m.kind )
                ]
        )
        markers


openedFileDecoder : Decoder OpenedFilePayload
openedFileDecoder =
    Decode.succeed OpenedFilePayload
        |> andMap (Decode.field "path" Decode.string)
        |> andMap (Decode.field "name" Decode.string)
        |> andMap (Decode.field "language" Decode.string)
        |> andMap (Decode.field "sizeBytes" Decode.int)
        |> andMap (Decode.field "editable" Decode.bool)
        |> andMap (optField "uneditableReason" Decode.string)
        |> andMap (Decode.oneOf [ Decode.field "isImage" Decode.bool, Decode.succeed False ])
        |> andMap (optField "imageMime" Decode.string)
        |> andMap (optField "imageDataUrl" Decode.string)
        |> andMap (Decode.field "content" Decode.string)
        |> andMap (Decode.field "diskVersion" Decode.string)
        |> andMap (listField "gutter" gutterMarkerDecoder)


encodeDiagnostics : List EditorDiagnostic -> Encode.Value
encodeDiagnostics list =
    Encode.list
        (\d ->
            Encode.object
                [ ( "line", Encode.int d.line )
                , ( "col", Encode.int d.col )
                , ( "endLine", Encode.int d.endLine )
                , ( "endCol", Encode.int d.endCol )
                , ( "message", Encode.string d.message )
                , ( "severity", Encode.string d.severity )
                , ( "source", Encode.string d.source )
                ]
        )
        list


-- VS CODE EXTENSIONS


extThemeDecoder : Decoder ExtTheme
extThemeDecoder =
    Decode.map4 ExtTheme
        (Decode.field "id" Decode.string)
        (Decode.field "label" Decode.string)
        (Decode.field "extensionId" Decode.string)
        (Decode.oneOf [ Decode.field "isDark" Decode.bool, Decode.succeed True ])


extCommandDecoder : Decoder ExtCommand
extCommandDecoder =
    Decode.map4 ExtCommand
        (Decode.field "command" Decode.string)
        (Decode.field "title" Decode.string)
        (optField "category" Decode.string)
        (Decode.field "extensionId" Decode.string)


anyValueToString : Decode.Value -> String
anyValueToString val =
    case Decode.decodeValue Decode.string val of
        Ok s ->
            s

        Err _ ->
            case Decode.decodeValue Decode.bool val of
                Ok True ->
                    "true"

                Ok False ->
                    "false"

                Err _ ->
                    case Decode.decodeValue Decode.float val of
                        Ok f ->
                            String.fromFloat f

                        Err _ ->
                            ""


extSettingDecoder : Decoder ExtSetting
extSettingDecoder =
    Decode.succeed ExtSetting
        |> andMap (Decode.field "key" Decode.string)
        |> andMap (Decode.field "title" Decode.string)
        |> andMap (Decode.field "description" Decode.string)
        |> andMap (Decode.field "valueType" Decode.string)
        |> andMap (Decode.map anyValueToString (Decode.field "defaultValue" Decode.value))
        |> andMap (Decode.map anyValueToString (Decode.field "currentValue" Decode.value))
        |> andMap
            (Decode.oneOf
                [ Decode.field "currentValue" Decode.bool
                , Decode.field "defaultValue" Decode.bool
                , Decode.succeed False
                ]
            )
        |> andMap (listField "enumValues" Decode.string)
        |> andMap (Decode.field "extensionId" Decode.string)


installedExtensionDecoder : Decoder InstalledExtension
installedExtensionDecoder =
    Decode.succeed InstalledExtension
        |> andMap (Decode.field "id" Decode.string)
        |> andMap (Decode.field "publisher" Decode.string)
        |> andMap (Decode.field "name" Decode.string)
        |> andMap (Decode.field "displayName" Decode.string)
        |> andMap (Decode.field "version" Decode.string)
        |> andMap (Decode.field "description" Decode.string)
        |> andMap (Decode.field "enabled" Decode.bool)
        |> andMap (Decode.field "hasRuntime" Decode.bool)
        |> andMap (Decode.field "activeInHost" Decode.bool)
        |> andMap (optField "activationError" Decode.string)
        |> andMap (Decode.field "installPath" Decode.string)
        |> andMap (optField "iconDataUrl" Decode.string)
        |> andMap (listField "categories" Decode.string)
        |> andMap (listField "themes" extThemeDecoder)
        |> andMap (listField "commands" extCommandDecoder)
        |> andMap (listField "settings" extSettingDecoder)
        |> andMap (Decode.oneOf [ Decode.field "snippetsCount" Decode.int, Decode.succeed 0 ])


extensionsSnapshotDecoder : Decoder ExtensionsSnapshot
extensionsSnapshotDecoder =
    Decode.map4 ExtensionsSnapshot
        (listField "extensions" installedExtensionDecoder)
        (listField "themes" extThemeDecoder)
        (listField "commands" extCommandDecoder)
        (optField "hostRuntime" Decode.string)


marketplaceExtensionDecoder : Decoder MarketplaceExtension
marketplaceExtensionDecoder =
    Decode.succeed MarketplaceExtension
        |> andMap (Decode.field "id" Decode.string)
        |> andMap (Decode.field "namespace" Decode.string)
        |> andMap (Decode.field "name" Decode.string)
        |> andMap (Decode.field "displayName" Decode.string)
        |> andMap (Decode.field "version" Decode.string)
        |> andMap (Decode.field "description" Decode.string)
        |> andMap (Decode.oneOf [ Decode.field "downloadCount" Decode.int, Decode.succeed 0 ])
        |> andMap (optField "iconUrl" Decode.string)
        |> andMap (optField "downloadUrl" Decode.string)


marketplaceListDecoder : Decoder (List MarketplaceExtension)
marketplaceListDecoder =
    Decode.list marketplaceExtensionDecoder


extEventNameDecoder : Decoder ( String, Decode.Value )
extEventNameDecoder =
    Decode.map2 Tuple.pair
        (Decode.field "event" Decode.string)
        (Decode.oneOf [ Decode.field "data" Decode.value, Decode.succeed Encode.null ])


editorDiagnosticDecoder : Decoder EditorDiagnostic
editorDiagnosticDecoder =
    Decode.succeed EditorDiagnostic
        |> andMap (Decode.field "line" Decode.int)
        |> andMap (Decode.field "col" Decode.int)
        |> andMap (Decode.field "endLine" Decode.int)
        |> andMap (Decode.field "endCol" Decode.int)
        |> andMap (Decode.field "message" Decode.string)
        |> andMap (Decode.field "severity" Decode.string)
        |> andMap (Decode.field "source" Decode.string)


extDiagnosticsEventDecoder : Decoder ( String, List EditorDiagnostic )
extDiagnosticsEventDecoder =
    Decode.map2 Tuple.pair
        (Decode.field "path" Decode.string)
        (listField "diagnostics" editorDiagnosticDecoder)


extStatusBarItemDecoder : Decoder ExtStatusBarItem
extStatusBarItemDecoder =
    Decode.map4 ExtStatusBarItem
        (Decode.field "id" Decode.string)
        (Decode.field "text" Decode.string)
        (Decode.oneOf [ Decode.field "tooltip" Decode.string, Decode.succeed "" ])
        (optField "command" Decode.string)


extStatusBarEventDecoder : Decoder (List ExtStatusBarItem)
extStatusBarEventDecoder =
    listField "items" extStatusBarItemDecoder


extOutputEventDecoder : Decoder String
extOutputEventDecoder =
    Decode.map2 (\ch ln -> "[" ++ ch ++ "] " ++ ln)
        (Decode.oneOf [ Decode.field "channel" Decode.string, Decode.succeed "ext" ])
        (Decode.oneOf [ Decode.field "line" Decode.string, Decode.succeed "" ])


extMessageEventDecoder : Decoder String
extMessageEventDecoder =
    Decode.field "message" Decode.string


extWebviewEventDecoder : Decoder ExtWebviewPanel
extWebviewEventDecoder =
    Decode.map3 ExtWebviewPanel
        (Decode.field "id" Decode.string)
        (Decode.field "title" Decode.string)
        (Decode.field "html" Decode.string)



-- GIT


commitSummaryDecoder : Decoder CommitSummary
commitSummaryDecoder =
    Decode.map5 CommitSummary
        (Decode.field "hash" Decode.string)
        (Decode.field "shortHash" Decode.string)
        (Decode.field "subject" Decode.string)
        (Decode.field "author" Decode.string)
        (Decode.field "relativeTime" Decode.string)


changedFileDecoder : Decoder ChangedFileSummary
changedFileDecoder =
    Decode.succeed ChangedFileSummary
        |> andMap (Decode.field "path" Decode.string)
        |> andMap (optField "oldPath" Decode.string)
        |> andMap (Decode.field "folder" Decode.string)
        |> andMap (Decode.field "status" Decode.string)
        |> andMap (Decode.field "staged" Decode.bool)
        |> andMap (Decode.field "unstaged" Decode.bool)
        |> andMap (Decode.field "additions" Decode.int)
        |> andMap (Decode.field "deletions" Decode.int)
        |> andMap (Decode.field "isSpec" Decode.bool)
        |> andMap (Decode.field "isBinary" Decode.bool)


folderChangeDecoder : Decoder FolderChangeSummary
folderChangeDecoder =
    Decode.map4 FolderChangeSummary
        (Decode.field "folder" Decode.string)
        (Decode.field "fileCount" Decode.int)
        (Decode.field "additions" Decode.int)
        (Decode.field "deletions" Decode.int)


wordSegmentDecoder : Decoder WordSegment
wordSegmentDecoder =
    Decode.map2 WordSegment
        (Decode.field "text" Decode.string)
        (Decode.field "changed" Decode.bool)


diffLineDecoder : Decoder DiffLine
diffLineDecoder =
    Decode.map5 DiffLine
        (Decode.field "kind" Decode.string)
        (Decode.field "text" Decode.string)
        (optField "oldNo" Decode.int)
        (optField "newNo" Decode.int)
        (listField "segments" wordSegmentDecoder)


splitRowDecoder : Decoder SplitRow
splitRowDecoder =
    Decode.map2 SplitRow
        (optField "left" Decode.int)
        (optField "right" Decode.int)


hunkDecoder : Decoder Hunk
hunkDecoder =
    Decode.map8 Hunk
        (Decode.field "header" Decode.string)
        (Decode.field "oldStart" Decode.int)
        (Decode.field "oldCount" Decode.int)
        (Decode.field "newStart" Decode.int)
        (Decode.field "newCount" Decode.int)
        (Decode.field "section" Decode.string)
        (listField "lines" diffLineDecoder)
        (listField "splitRows" splitRowDecoder)


gitOverviewDecoder : Decoder GitOverview
gitOverviewDecoder =
    Decode.succeed GitOverview
        |> andMap (Decode.field "isRepo" Decode.bool)
        |> andMap (Decode.field "branch" Decode.string)
        |> andMap (Decode.field "headShort" Decode.string)
        |> andMap (optField "upstream" Decode.string)
        |> andMap (Decode.field "ahead" Decode.int)
        |> andMap (Decode.field "behind" Decode.int)
        |> andMap (Decode.field "mode" Decode.string)
        |> andMap (Decode.field "target" Decode.string)
        |> andMap (Decode.field "compareLabel" Decode.string)
        |> andMap (listField "branches" Decode.string)
        |> andMap (listField "recentCommits" commitSummaryDecoder)
        |> andMap (listField "files" changedFileDecoder)
        |> andMap (listField "folders" folderChangeDecoder)
        |> andMap (Decode.field "totalAdditions" Decode.int)
        |> andMap (Decode.field "totalDeletions" Decode.int)
        |> andMap (optField "specDiff" specDiffDecoder)


fileDiffDecoder : Decoder FileDiff
fileDiffDecoder =
    Decode.succeed FileDiff
        |> andMap (Decode.field "path" Decode.string)
        |> andMap (optField "oldPath" Decode.string)
        |> andMap (Decode.field "status" Decode.string)
        |> andMap (Decode.field "additions" Decode.int)
        |> andMap (Decode.field "deletions" Decode.int)
        |> andMap (Decode.field "isBinary" Decode.bool)
        |> andMap (Decode.field "isSpec" Decode.bool)
        |> andMap (listField "hunks" hunkDecoder)
        |> andMap (optField "specItemChange" itemChangeDecoder)



-- SPEC


deprecationDecoder : Decoder SpecDeprecation
deprecationDecoder =
    Decode.map2 SpecDeprecation
        (Decode.field "reason" Decode.string)
        (listField "replacedBy" Decode.string)


reqVersionDecoder : Decoder SpecRequirementVersion
reqVersionDecoder =
    Decode.map5 SpecRequirementVersion
        (Decode.field "version" Decode.int)
        (Decode.field "text" Decode.string)
        (optField "level" Decode.string)
        (Decode.field "reason" Decode.string)
        (optField "date" Decode.string)


requirementDecoder : Decoder SpecRequirement
requirementDecoder =
    Decode.map8 SpecRequirement
        (Decode.field "id" Decode.string)
        (Decode.field "text" Decode.string)
        (optField "level" Decode.string)
        (optField "version" Decode.int)
        (listField "history" reqVersionDecoder)
        (listField "dependsOn" Decode.string)
        (listField "related" Decode.string)
        (optField "deprecation" deprecationDecoder)


storyDecoder : Decoder SpecStory
storyDecoder =
    Decode.map8 SpecStory
        (Decode.field "id" Decode.string)
        (optField "as" Decode.string)
        (optField "want" Decode.string)
        (optField "soThat" Decode.string)
        (optField "text" Decode.string)
        (listField "requirements" Decode.string)
        (listField "related" Decode.string)
        (optField "deprecation" deprecationDecoder)


rawJsonDisplayDecoder : Decoder ( Encode.Value, String, List String )
rawJsonDisplayDecoder =
    Decode.value
        |> Decode.map
            (\raw ->
                case Decode.decodeValue Decode.string raw of
                    Ok s ->
                        ( raw, s, [] )

                    Err _ ->
                        case Decode.decodeValue Decode.float raw of
                            Ok num ->
                                ( raw, String.fromFloat num, [] )

                            Err _ ->
                                case Decode.decodeValue (Decode.list Decode.string) raw of
                                    Ok items ->
                                        ( raw, String.join ", " items, items )

                                    Err _ ->
                                        ( raw, Encode.encode 0 raw, [] )
            )


rawDarkDecoder : Decoder ( Maybe Encode.Value, Maybe String, List String )
rawDarkDecoder =
    Decode.oneOf
        [ Decode.field "dark" Decode.value
            |> Decode.map
                (\raw ->
                    if raw == Encode.null then
                        ( Nothing, Nothing, [] )

                    else
                        case Decode.decodeValue Decode.string raw of
                            Ok s ->
                                ( Just raw, Just s, [] )

                            Err _ ->
                                case Decode.decodeValue (Decode.list Decode.string) raw of
                                    Ok items ->
                                        ( Just raw, Just (String.join ", " items), items )

                                    Err _ ->
                                        ( Just raw, Nothing, [] )
                )
        , Decode.succeed ( Nothing, Nothing, [] )
        ]


valueChangeDecoder : Decoder SpecValueChange
valueChangeDecoder =
    Decode.map2 Tuple.pair
        (Decode.field "value" rawJsonDisplayDecoder)
        rawDarkDecoder
        |> Decode.andThen
            (\( ( rawVal, disp, _ ), ( rawDark, darkStr, darkItems ) ) ->
                Decode.map2 (SpecValueChange rawVal disp rawDark darkStr darkItems)
                    (Decode.field "reason" Decode.string)
                    (optField "date" Decode.string)
            )


specValueDecoder : Decoder SpecValue
specValueDecoder =
    Decode.map2 Tuple.pair
        (Decode.field "value" rawJsonDisplayDecoder)
        rawDarkDecoder
        |> Decode.andThen
            (\( ( rawVal, disp, items ), ( rawDark, darkStr, darkItems ) ) ->
                Decode.succeed
                    (\id vType unit desc rel dep hist ->
                        { id = id
                        , valueType = vType
                        , rawValue = rawVal
                        , displayValue = disp
                        , listItems = items
                        , rawDark = rawDark
                        , dark = darkStr
                        , darkList = darkItems
                        , unit = unit
                        , description = desc
                        , related = rel
                        , deprecation = dep
                        , history = hist
                        }
                    )
                    |> andMap (Decode.field "id" Decode.string)
                    |> andMap (Decode.field "type" Decode.string)
                    |> andMap (optField "unit" Decode.string)
                    |> andMap (optField "description" Decode.string)
                    |> andMap (listField "related" Decode.string)
                    |> andMap (optField "deprecation" deprecationDecoder)
                    |> andMap (listField "history" valueChangeDecoder)
            )


figureDecoder : Decoder SpecFigure
figureDecoder =
    Decode.map7 SpecFigure
        (optField "id" Decode.string)
        (Decode.field "src" Decode.string)
        (optField "alt" Decode.string)
        (optField "caption" Decode.string)
        (listField "dependsOn" Decode.string)
        (listField "related" Decode.string)
        (optField "deprecation" deprecationDecoder)


sharedDecoder : Decoder SpecShared
sharedDecoder =
    Decode.map2 SpecShared
        (Decode.field "id" Decode.string)
        (optField "logo" Decode.string)


groundworkDecoder : Decoder SpecGroundwork
groundworkDecoder =
    Decode.oneOf
        [ Decode.map (\t -> { text = t, ways = [] }) Decode.string
        , Decode.map2 SpecGroundwork
            (Decode.field "text" Decode.string)
            (listField "ways" Decode.string)
        ]


importValueDecoder : Decoder SpecImportValue
importValueDecoder =
    Decode.map2 Tuple.pair
        (Decode.field "value" rawJsonDisplayDecoder)
        rawDarkDecoder
        |> Decode.andThen
            (\( ( rawVal, disp, _ ), ( rawDark, darkStr, _ ) ) ->
                Decode.map2
                    (\id reason ->
                        { id = id
                        , rawValue = rawVal
                        , displayValue = disp
                        , rawDark = rawDark
                        , dark = darkStr
                        , reason = reason
                        }
                    )
                    (Decode.field "id" Decode.string)
                    (Decode.field "reason" Decode.string)
            )


importWaiverDecoder : Decoder SpecImportWaiver
importWaiverDecoder =
    Decode.map2 SpecImportWaiver
        (Decode.field "ref" Decode.string)
        (Decode.field "reason" Decode.string)


importDecoder : Decoder SpecImport
importDecoder =
    Decode.map8 SpecImport
        (Decode.field "id" Decode.string)
        (Decode.field "at" Decode.string)
        (Decode.field "from" Decode.string)
        (Decode.field "commit" Decode.string)
        (Decode.field "tree" Decode.string)
        (optField "order" Decode.float)
        (listField "values" importValueDecoder)
        (listField "waived" importWaiverDecoder)


specItemDecoder : Decoder SpecItem
specItemDecoder =
    Decode.succeed SpecItem
        |> andMap (optField "$schema" Decode.string)
        |> andMap (Decode.field "title" Decode.string)
        |> andMap (optField "summary" Decode.string)
        |> andMap (optField "deprecation" deprecationDecoder)
        |> andMap (optField "order" Decode.float)
        |> andMap (optField "layout" Decode.string)
        |> andMap (optField "description" Decode.string)
        |> andMap (listField "stories" storyDecoder)
        |> andMap (listField "requirements" requirementDecoder)
        |> andMap (listField "values" specValueDecoder)
        |> andMap (listField "figures" figureDecoder)
        |> andMap (listField "dependsOn" Decode.string)
        |> andMap (listField "related" Decode.string)
        |> andMap (listField "imports" importDecoder)
        |> andMap (optField "shared" sharedDecoder)
        |> andMap (listField "groundwork" groundworkDecoder)


specNodeDecoder : Decoder SpecNode
specNodeDecoder =
    Decode.succeed SpecNode
        |> andMap (Decode.field "id" Decode.string)
        |> andMap (Decode.field "name" Decode.string)
        |> andMap (Decode.field "title" Decode.string)
        |> andMap (optField "file" Decode.string)
        |> andMap (optField "error" Decode.string)
        |> andMap (optField "item" specItemDecoder)
        |> andMap (listField "children" Decode.string)
        |> andMap (optField "parent" Decode.string)
        |> andMap (Decode.field "isReworked" Decode.bool)


specProblemDecoder : Decoder SpecProblem
specProblemDecoder =
    Decode.map2 SpecProblem
        (Decode.field "file" Decode.string)
        (Decode.field "message" Decode.string)


specCountsDecoder : Decoder SpecCounts
specCountsDecoder =
    Decode.map6 SpecCounts
        (Decode.field "items" Decode.int)
        (Decode.field "requirements" Decode.int)
        (Decode.field "deprecated" Decode.int)
        (Decode.field "stories" Decode.int)
        (Decode.field "values" Decode.int)
        (Decode.oneOf [ Decode.field "figures" Decode.int, Decode.succeed 0 ])


loadedSpecDecoder : Decoder LoadedSpec
loadedSpecDecoder =
    Decode.succeed
        (\hasSpec source rwActive rwIds nodeList shared own rels assets probs counts ->
            { hasSpec = hasSpec
            , source = source
            , reworkActive = rwActive
            , reworkedIds = rwIds
            , nodes = Dict.fromList (List.map (\n -> ( n.id, n )) nodeList)
            , rootChildrenShared = shared
            , rootChildrenOwn = own
            , relations = rels
            , assets = assets
            , problems = probs
            , counts = counts
            }
        )
        |> andMap (Decode.field "hasSpec" Decode.bool)
        |> andMap (Decode.field "source" Decode.string)
        |> andMap (Decode.field "reworkActive" Decode.bool)
        |> andMap (listField "reworkedIds" Decode.string)
        |> andMap (listField "nodes" specNodeDecoder)
        |> andMap (listField "rootChildrenShared" Decode.string)
        |> andMap (listField "rootChildrenOwn" Decode.string)
        |> andMap (Decode.oneOf [ Decode.field "relations" (Decode.dict (Decode.list Decode.string)), Decode.succeed Dict.empty ])
        |> andMap (Decode.oneOf [ Decode.field "assets" (Decode.dict Decode.string), Decode.succeed Dict.empty ])
        |> andMap (listField "problems" specProblemDecoder)
        |> andMap (Decode.field "counts" specCountsDecoder)



-- SPEC DIFF


inlinePartDecoder : Decoder InlinePart
inlinePartDecoder =
    Decode.map2 InlinePart
        (Decode.field "text" Decode.string)
        (Decode.field "kind" Decode.string)


fieldChangeDecoder : Decoder FieldChange
fieldChangeDecoder =
    Decode.map4 FieldChange
        (Decode.field "field" Decode.string)
        (optField "before" Decode.string)
        (optField "after" Decode.string)
        (optField "inline" (Decode.list inlinePartDecoder))


versionChangeDecoder : Decoder VersionChange
versionChangeDecoder =
    Decode.field "kind" Decode.string
        |> Decode.andThen
            (\k ->
                if k == "bumped" then
                    Decode.map3 (\f t r -> VersionBumped { from = f, to = t, reason = r })
                        (Decode.field "from" Decode.int)
                        (Decode.field "to" Decode.int)
                        (optField "reason" Decode.string)

                else
                    Decode.map (\at -> VersionSame { at = at })
                        (Decode.field "at" Decode.int)
            )


reqMoveDecoder : Decoder RequirementMove
reqMoveDecoder =
    Decode.map2 RequirementMove
        (optField "from" Decode.string)
        (optField "to" Decode.string)


reqChangeDecoder : Decoder RequirementChange
reqChangeDecoder =
    Decode.map8 RequirementChange
        (Decode.field "id" Decode.string)
        (Decode.field "kind" Decode.string)
        (optField "before" requirementDecoder)
        (optField "after" requirementDecoder)
        (optField "inlineText" (Decode.list inlinePartDecoder))
        (optField "weakened" Decode.string)
        (optField "version" versionChangeDecoder)
        (optField "moved" reqMoveDecoder)


storyChangeDecoder : Decoder StoryChange
storyChangeDecoder =
    Decode.map6 StoryChange
        (Decode.field "id" Decode.string)
        (Decode.field "kind" Decode.string)
        (optField "before" storyDecoder)
        (optField "after" storyDecoder)
        (optField "inlineText" (Decode.list inlinePartDecoder))
        (optField "weakened" Decode.string)


valueChangeDiffDecoder : Decoder ValueChange
valueChangeDiffDecoder =
    Decode.map7 ValueChange
        (Decode.field "id" Decode.string)
        (Decode.field "kind" Decode.string)
        (optField "before" specValueDecoder)
        (optField "after" specValueDecoder)
        (optField "reason" Decode.string)
        (Decode.field "unexplained" Decode.bool)
        (optField "weakened" Decode.string)


figureChangeDecoder : Decoder FigureChange
figureChangeDecoder =
    Decode.map6 FigureChange
        (optField "id" Decode.string)
        (Decode.field "src" Decode.string)
        (Decode.field "kind" Decode.string)
        (optField "before" figureDecoder)
        (optField "after" figureDecoder)
        (optField "weakened" Decode.string)


itemChangeDecoder : Decoder ItemChange
itemChangeDecoder =
    Decode.succeed ItemChange
        |> andMap (Decode.field "id" Decode.string)
        |> andMap (Decode.field "title" Decode.string)
        |> andMap (optField "file" Decode.string)
        |> andMap (Decode.field "kind" Decode.string)
        |> andMap (optField "movedFrom" Decode.string)
        |> andMap (optField "weakened" Decode.string)
        |> andMap (listField "fields" fieldChangeDecoder)
        |> andMap (listField "stories" storyChangeDecoder)
        |> andMap (listField "requirements" reqChangeDecoder)
        |> andMap (listField "values" valueChangeDiffDecoder)
        |> andMap (listField "figures" figureChangeDecoder)
        |> andMap (listField "unchangedRequirements" requirementDecoder)


kindCountsDecoder : Decoder KindCounts
kindCountsDecoder =
    Decode.map4 KindCounts
        (Decode.field "added" Decode.int)
        (Decode.field "changed" Decode.int)
        (Decode.field "moved" Decode.int)
        (Decode.field "removed" Decode.int)


specDiffCountsDecoder : Decoder SpecDiffCounts
specDiffCountsDecoder =
    Decode.map5 SpecDiffCounts
        (Decode.field "items" kindCountsDecoder)
        (Decode.field "requirements" kindCountsDecoder)
        (Decode.field "stories" kindCountsDecoder)
        (Decode.field "values" kindCountsDecoder)
        (Decode.field "weakened" Decode.int)


weakenedNoticeDecoder : Decoder WeakenedNotice
weakenedNoticeDecoder =
    Decode.map4 WeakenedNotice
        (Decode.field "itemId" Decode.string)
        (Decode.field "itemTitle" Decode.string)
        (optField "entryId" Decode.string)
        (Decode.field "message" Decode.string)


specDiffDecoder : Decoder SpecDiff
specDiffDecoder =
    Decode.map5 SpecDiff
        (Decode.field "baseLabel" Decode.string)
        (Decode.field "targetLabel" Decode.string)
        (listField "items" itemChangeDecoder)
        (Decode.field "counts" specDiffCountsDecoder)
        (listField "weakenedNotices" weakenedNoticeDecoder)


reconcileEntryDecoder : Decoder ToReconcileEntry
reconcileEntryDecoder =
    Decode.map6 ToReconcileEntry
        (Decode.field "key" Decode.string)
        (Decode.field "kind" Decode.string)
        (Decode.field "label" Decode.string)
        (Decode.field "nodeId" Decode.string)
        (Decode.field "text" Decode.string)
        (listField "because" Decode.string)


reworkReviewDecoder : Decoder ReworkReview
reworkReviewDecoder =
    Decode.map4 ReworkReview
        (Decode.field "diff" specDiffDecoder)
        (listField "reconcile" reconcileEntryDecoder)
        (Decode.field "handoverPrompt" Decode.string)
        (listField "changedFiles" Decode.string)


specTaskPreparedDecoder : Decoder ( String, String )
specTaskPreparedDecoder =
    Decode.map2 Tuple.pair
        (Decode.field "title" Decode.string)
        (Decode.field "prompt" Decode.string)



-- SPEC ENCODERS (FOR REWORK EDITS)


encodeSpecItem : SpecItem -> Encode.Value
encodeSpecItem item =
    Encode.object
        (List.filterMap identity
            [ Maybe.map (\s -> ( "$schema", Encode.string s )) item.schema
            , Just ( "title", Encode.string item.title )
            , optStr "summary" item.summary
            , Maybe.map (\d -> ( "deprecation", encodeDeprecation d )) item.deprecation
            , Maybe.map (\o -> ( "order", Encode.float o )) item.order
            , case item.layout of
                Just "board" ->
                    Just ( "layout", Encode.string "board" )

                _ ->
                    Nothing
            , optStr "description" item.description
            , nonEmpty "stories" encodeStory item.stories
            , nonEmpty "requirements" encodeRequirement item.requirements
            , nonEmpty "values" encodeSpecValue item.values
            , nonEmpty "figures" encodeFigure item.figures
            , nonEmpty "dependsOn" Encode.string item.dependsOn
            , nonEmpty "related" Encode.string item.related
            , nonEmpty "imports" encodeImport item.imports
            , Maybe.map (\sh -> ( "shared", encodeShared sh )) item.shared
            , nonEmpty "groundwork" encodeGroundwork item.groundwork
            ]
        )


encodeDeprecation : SpecDeprecation -> Encode.Value
encodeDeprecation dep =
    Encode.object
        (List.filterMap identity
            [ Just ( "reason", Encode.string dep.reason )
            , nonEmpty "replacedBy" Encode.string dep.replacedBy
            ]
        )


encodeStory : SpecStory -> Encode.Value
encodeStory st =
    Encode.object
        (List.filterMap identity
            (case st.text of
                Just direct ->
                    [ Just ( "id", Encode.string st.id )
                    , Just ( "text", Encode.string direct )
                    , nonEmpty "requirements" Encode.string st.requirements
                    , nonEmpty "related" Encode.string st.related
                    , Maybe.map (\d -> ( "deprecation", encodeDeprecation d )) st.deprecation
                    ]

                Nothing ->
                    [ Just ( "id", Encode.string st.id )
                    , Just ( "as", Encode.string (Maybe.withDefault "" st.asWho) )
                    , Just ( "want", Encode.string (Maybe.withDefault "" st.want) )
                    , optStr "soThat" st.soThat
                    , nonEmpty "requirements" Encode.string st.requirements
                    , nonEmpty "related" Encode.string st.related
                    , Maybe.map (\d -> ( "deprecation", encodeDeprecation d )) st.deprecation
                    ]
            )
        )


encodeReqVersion : SpecRequirementVersion -> Encode.Value
encodeReqVersion ver =
    Encode.object
        (List.filterMap identity
            [ Just ( "version", Encode.int ver.version )
            , Just ( "text", Encode.string ver.text )
            , optStr "level" ver.level
            , Just ( "reason", Encode.string ver.reason )
            , optStr "date" ver.date
            ]
        )


encodeRequirement : SpecRequirement -> Encode.Value
encodeRequirement req =
    Encode.object
        (List.filterMap identity
            [ Just ( "id", Encode.string req.id )
            , Just ( "text", Encode.string req.text )
            , case req.level of
                Just "must" ->
                    Nothing

                Just lvl ->
                    Just ( "level", Encode.string lvl )

                Nothing ->
                    Nothing
            , case req.version of
                Just v ->
                    if v > 1 then
                        Just ( "version", Encode.int v )

                    else
                        Nothing

                Nothing ->
                    Nothing
            , nonEmpty "history" encodeReqVersion req.history
            , nonEmpty "dependsOn" Encode.string req.dependsOn
            , nonEmpty "related" Encode.string req.related
            , Maybe.map (\d -> ( "deprecation", encodeDeprecation d )) req.deprecation
            ]
        )


encodeValueChange : SpecValueChange -> Encode.Value
encodeValueChange vc =
    Encode.object
        (List.filterMap identity
            [ Just ( "value", vc.rawValue )
            , Maybe.map (\d -> ( "dark", d )) vc.rawDark
            , Just ( "reason", Encode.string vc.reason )
            , optStr "date" vc.date
            ]
        )


encodeSpecValue : SpecValue -> Encode.Value
encodeSpecValue val =
    Encode.object
        (List.filterMap identity
            [ Just ( "id", Encode.string val.id )
            , Just ( "type", Encode.string val.valueType )
            , Just ( "value", val.rawValue )
            , Maybe.map (\d -> ( "dark", d )) val.rawDark
            , optStr "unit" val.unit
            , optStr "description" val.description
            , nonEmpty "related" Encode.string val.related
            , Maybe.map (\d -> ( "deprecation", encodeDeprecation d )) val.deprecation
            , nonEmpty "history" encodeValueChange val.history
            ]
        )


encodeFigure : SpecFigure -> Encode.Value
encodeFigure fig =
    Encode.object
        (List.filterMap identity
            [ optStr "id" fig.id
            , Just ( "src", Encode.string fig.src )
            , optStr "alt" fig.alt
            , optStr "caption" fig.caption
            , nonEmpty "dependsOn" Encode.string fig.dependsOn
            , nonEmpty "related" Encode.string fig.related
            , Maybe.map (\d -> ( "deprecation", encodeDeprecation d )) fig.deprecation
            ]
        )


encodeShared : SpecShared -> Encode.Value
encodeShared sh =
    Encode.object
        (List.filterMap identity
            [ Just ( "id", Encode.string sh.id )
            , optStr "logo" sh.logo
            ]
        )


encodeGroundwork : SpecGroundwork -> Encode.Value
encodeGroundwork gw =
    if List.isEmpty gw.ways then
        Encode.string gw.text

    else
        Encode.object
            [ ( "text", Encode.string gw.text )
            , ( "ways", Encode.list Encode.string gw.ways )
            ]


encodeImport : SpecImport -> Encode.Value
encodeImport imp =
    Encode.object
        (List.filterMap identity
            [ Just ( "id", Encode.string imp.id )
            , Just ( "at", Encode.string imp.at )
            , Just ( "from", Encode.string imp.from )
            , Just ( "commit", Encode.string imp.commit )
            , Just ( "tree", Encode.string imp.tree )
            , Maybe.map (\o -> ( "order", Encode.float o )) imp.order
            , nonEmpty "values"
                (\v ->
                    Encode.object
                        (List.filterMap identity
                            [ Just ( "id", Encode.string v.id )
                            , Just ( "value", v.rawValue )
                            , Maybe.map (\d -> ( "dark", d )) v.rawDark
                            , Just ( "reason", Encode.string v.reason )
                            ]
                        )
                )
                imp.values
            , nonEmpty "waived"
                (\w ->
                    Encode.object
                        [ ( "ref", Encode.string w.ref )
                        , ( "reason", Encode.string w.reason )
                        ]
                )
                imp.waived
            ]
        )


optStr : String -> Maybe String -> Maybe ( String, Encode.Value )
optStr key val =
    case val of
        Just s ->
            if String.isEmpty s then
                Nothing

            else
                Just ( key, Encode.string s )

        Nothing ->
            Nothing


nonEmpty : String -> (a -> Encode.Value) -> List a -> Maybe ( String, Encode.Value )
nonEmpty key enc items =
    if List.isEmpty items then
        Nothing

    else
        Just ( key, Encode.list enc items )


andMap : Decoder a -> Decoder (a -> b) -> Decoder b
andMap =
    Decode.map2 (|>)
