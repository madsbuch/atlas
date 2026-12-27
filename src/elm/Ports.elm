port module Ports exposing (fromBackend, sendCmd, toBackend)

-- Typed port boundary between Elm and the Tauri TypeScript bridge.
-- Spec: ENG-1, ENG-2

import Json.Decode as Decode
import Json.Encode as Encode


port toBackend : Encode.Value -> Cmd msg


port fromBackend : (Decode.Value -> msg) -> Sub msg


sendCmd : String -> List ( String, Encode.Value ) -> Cmd msg
sendCmd cmd fields =
    toBackend
        (Encode.object
            [ ( "cmd", Encode.string cmd )
            , ( "payload", Encode.object fields )
            ]
        )
