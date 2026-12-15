# TOML-jai

![](https://img.shields.io/badge/Jai-beta%200.3.002-blue.svg)

A module for TOML support. It provides functionality to read/write TOML files and convert them directly to/from Jai data structures.

- Full TOML `v1.1.0` & `v1.0.0` support.
- All run-time data types are supported (including `pointer`, `array`, `any`).
- Generic data is supported through the [Toml.Value](src/data.jai) struct.
- Dates/times are supported types provided in [datetime.jai](src/datetime.jai) (until Jai has native types, Apollo_time.Calendar_Time is not usable here).
- Modifying the default behavior like: renaming, omitting, changing Type representation like Hash_Tables, enum as int, extra validation, or handling complex data like binary encodings are supported through [custom handlers](examples/custom_handlers.jai). 

## Deserialize
```jai
ok, my_struct := Toml.string_to_type(toml_string, My_Struct);
```
- Read TOML directly into any (nested) struct or generic `Toml.Value`.
- Any field missing in the TOML fails unless annotated with `@serialize:default` or `#overlay` members. Any superfluous fields in the TOML are ignored.
- Compile-time constants are ignored and not compared.
- The parser assures the input is fully [TOML spec](https://toml.io/en/v1.1.0) compliant.

## Serialize
```jai
ok, toml_string := Toml.type_to_string(my_struct);
```
- Write any (nested) struct or `Toml.Value` to TOML string.
- Null pointers/null Anys by default are written as `"~null~"`, this can be controlled via the context member `toml.null_value`.
- Compile-time `constants` & `imports` as well as `#overlay` members are skipped.

## Error handling
Success -> bool  
Error message -> interceptable logger
- Asserts are used to confirm correct implementation of the module. A triggered assert indicates a bug.
- Input data errors are flagged by the return boolean indicating the success of the operation. If a procedure indicates failure the reason will be found in the error log.
- To prevent the TOML module from writing to the error log or to redirect it, the user can set a catching or wrapping logger in the context, see [examples](examples/first.jai).

## Memory management & lifetime
Set a context.allocator:
```jai
Toml.string_to_type(toml_string, My_Struct,, my_alloc);
defer release(my_alloc);
```
Dynamically sized data like arrays and strings are returned on the provided context allocator. As such, the safe lifetime of all returned objects ends when the memory of the allocator is released.
- Allocation for returned data are in the context allocator. Instead of free_x() or deinit_x() procedures the user is expected to push an allocator such that all data can be dropped together.
- None of the returned data references allocated data of the input arguments (except `*_shared_memory` procedures).
- The `temp` allocator is used for intermediate data and error messages, `temp` is released back to the storage mark it started at (unless the `context.allocator` was set to `temp`).
- In most cases this means that only the returned data will be left allocated on the context allocator.

## Custom handlers

`using Toml` brings in the handlers for `Toml.Value`, dates and times, and numeric formatting. With a qualified import, choose individual groups as shown in [handler scopes](examples/handler_scopes.jai). [Tagged unions](examples/union_and_overlay.jai) work without importing any handlers. When writing a parsed value hidden in `Any`, include `Type.[Toml.Value]` as shown in [nested handlers](examples/nested_handlers.jai).

Define `custom_to_value` or `custom_from_value` in the caller's scope to change how a type is written or read. This handler writes a `Mode` enum as an integer.

```jai
custom_to_value :: (mode: Mode) -> ok:=false, toml:Toml.Value=.{} {
    return true, .{kind=.INT, int_value=cast(s64, mode)};
}
```

After generic specialization, the writer must take exactly `T` and the reader must take `*T` as its second argument. A `[]u8` handler covers only array views. `#type,isa` inherits handlers from its base. `#type,distinct` uses reflection unless it has its own handler.

If an implicit conversion hides a generic handler or chained `#type,isa` variants cause ambiguity, define an exact overload. See `variant_handlers` in [handler scopes](examples/handler_scopes.jai).

See [custom handlers](examples/custom_handlers.jai) for hash tables and how to set `context.toml.modify_type_info` to preserve `using` members or rename fields. See [handler scopes](examples/handler_scopes.jai) for per-call customization, [nested handlers](examples/nested_handlers.jai) for member notes and `Any`, and [formatting control](examples/formatting_control.jai) for numeric formatting.

## Testing
> The `jai` and optionally `toml-test` executables should be in the PATH.

```sh
jai ./tests.jai
```
The module is tested by compiling and running the examples. The command above does that for all examples. It will also run the tests from `toml-test` if the executable can be found in the PATH or the [tools/toml-test](tools/toml-test) directory.

## Implementation

### Two-step (de)serialization
The module supports both Typed as well as Generic data using Toml.Value. To avoid having to maintain 2 implementations the Typed version is implemented by going through the Generic version. As a result there are some extra data copies/allocations as well as limitations like no support for integers > S64_MAX and slightly reduced accuracy for float due to intermediate conversion through float64.

### Type reflection

The module uses runtime reflection to traverse data. When a handler name is visible, [handlers.jai](src/handlers.jai) checks at compile time which reachable types match the caller's overloads. Only matching types add runtime checks. When none match, the existing reflection procedure handles the conversion directly.

### Customization points

#### Custom handler design goals

- Keep the core TOML conversion code simple.
- Support types defined in other modules without requiring changes to their fields or notes.
- Let callers choose different representations for the same type by defining handlers in different scopes.
- Allow changes to individual fields during conversion without copying an entire hierarchy into separate serialization structs.
- Let callers choose which built-in handler groups to bring into scope.

#### Null values

The context member `toml.null_value` is introduced as a customization point as it would otherwise be relatively complicated to catch all cases where pointers can occur. toml.null_value can be any kind of Toml.Value, by default it is a string of value `"~null~"`. Deserialization of the value `"~null~"` for a `*string` member can be surprising as it would result into a null pointer instead of a string with value `"~null~"`. The `~`s are added to make it a string that is less likely to occur naturally.
Alternative sentinel values like the empty table `{}` which is the equivalent of a struct without members are not chosen as due to `@serialize:default` it is also equivalent to a struct with all optional members.

### Lexer
The tokenization/lexer phase completes before the parser starts. As a result memory needs to be allocated to store the tokens. There is no particular reason for this implementation other than that I wanted to experiment with this type of lexer. Unlike traditional lexers the one implemented here does not parse the tokens into literals like int/float/etc it just determines the ranges for strings and token scopes. It is the responsibility of the parser to interpret the string when it has more context.
