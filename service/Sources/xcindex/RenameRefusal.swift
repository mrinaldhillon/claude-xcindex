import Foundation

// MARK: - Refusal

struct Refusal: Codable {
    let reason: String
    let message: String
    let remediation: String
}

enum RefusalReason {
    case disabledByEnv
    case invalidIdentifier(details: String)
    case synthesizedSymbolNotRenameable
    case sdkSymbolRename(defPath: String)
    case overridesSymbolOutsideProject(name: String, usr: String)
    case notAPlainIdentifier(name: String)
    case nameKnownToCompiler(name: String)
    case localSymbol(name: String)
    case generatedSource(path: String)
    case usrNotFound(usr: String)

    func refusal() -> Refusal {
        Refusal(reason: code, message: message, remediation: remediation)
    }

    /// The code in the plan (docs/tools-reference.md, Refusals).
    private var code: String {
        switch self {
        case .disabledByEnv:
            "disabled_by_env"
        case .invalidIdentifier:
            "invalid_identifier"
        case .synthesizedSymbolNotRenameable:
            "synthesized_symbol_not_renameable"
        case .sdkSymbolRename:
            "sdk_symbol_rename"
        case .overridesSymbolOutsideProject:
            "overrides_symbol_outside_project"
        case .notAPlainIdentifier:
            "not_a_plain_identifier"
        case .nameKnownToCompiler:
            "name_known_to_compiler"
        case .generatedSource:
            "generated_source"
        case .localSymbol:
            "local_symbol"
        case .usrNotFound:
            "usr_not_found"
        }
    }

    /// Why there is no plan.
    private var message: String {
        switch self {
        case .disabledByEnv:
            "plan_rename is disabled via XCINDEX_DISABLE_PLAN_RENAME=1."
        case .invalidIdentifier(let details):
            "The proposed newName is not a valid Swift identifier: \(details)."
        case .synthesizedSymbolNotRenameable:
            "The symbol is synthesized by the compiler (e.g. Codable-generated init, protocol default witness, property-wrapper accessor) and has no rewritable source range."
        case .sdkSymbolRename(let path):
            "The symbol's canonical declaration lives in an SDK at \(path). SDK symbols cannot be renamed from an application project."
        case .overridesSymbolOutsideProject(let name, let usr):
            "The symbol, or one renamed with it, overrides or implements \(name) (\(usr)), which the project does not declare: it is the SDK's or a dependency's, and its name cannot change."
        case .notAPlainIdentifier(let name):
            "'\(name)' is not a name another identifier can take the place of: an operator, or init, deinit or subscript, whose uses are written without it."
        case .nameKnownToCompiler(let name):
            "The compiler looks for '\(name)' by that name. Under another name the code does not build, or does something else: without its CodingKeys a type is encoded under its properties' names."
        case .generatedSource(let path):
            "The symbol is declared in \(path), which the build generates and writes again."
        case .localSymbol(let name):
            "'\(name)' is a parameter. The index does not hold all its uses in the body, nor its label at the calls."
        case .usrNotFound(let usr):
            "The index has no definition occurrence for USR \(usr). The symbol may have been removed, or the project was not built with indexing enabled."
        }
    }

    /// What to do instead.
    private var remediation: String {
        switch self {
        case .disabledByEnv:
            "Unset the XCINDEX_DISABLE_PLAN_RENAME environment variable and retry."
        case .invalidIdentifier:
            "Choose a name starting with a letter or underscore, containing only letters, digits, and underscores. Avoid Swift keywords."
        case .synthesizedSymbolNotRenameable:
            "Rename the underlying declaration site instead. Run find_definition on the USR to inspect the resolved location."
        case .sdkSymbolRename:
            "If you meant to rename a local symbol of the same name, use find_symbol to disambiguate and pick the non-SDK USR."
        case .overridesSymbolOutsideProject:
            "Keep the name. If the override or conformance is meant to go, list the sites with find_overrides and find_references, and edit them by hand."
        case .notAPlainIdentifier:
            "Use find_references for the sites, and edit them by hand. To rename a type, pass the type's own USR."
        case .nameKnownToCompiler:
            "Keep the name. If the declaration is not meant for the compiler, list its uses with find_references and edit them by hand."
        case .generatedSource:
            "Rename what the file is generated from (a resource, an asset, a build tool's input), then build."
        case .localSymbol:
            "Rename it by hand in the declaration. If it is also the argument label, use find_references on the function for the calls."
        case .usrNotFound:
            "Rebuild the project in Xcode, verify the USR via find_symbol, or check the index store path with status."
        }
    }
}
