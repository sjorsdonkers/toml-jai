#add_context toml: Toml_Context;
Toml_Context :: struct {
    version := Format_Version.V1_1_0;

    // The Value used to represent null values in the toml.
    null_value    := Value.{kind=.STRING, string_value="~null~"};

    // The default formatting for int and float values, per-member formatting can override these.
    default_format_int:   FormatInt;
    default_format_float: FormatFloat;

    index_threshold := 16; // Minimum number of keys before using a hashmap for table lookups.

    // Called for structs and unions in both directions. Preserve union member indices.
    modify_type_info := modify_type_info_cached;

    // Each public conversion starts with its own handlers and caches.
    type_to_value := default_type_to_value;
    value_to_type := default_value_to_type;
    type_info_cache: Table(*Type_Info_Struct, *Type_Info_Struct);
    index_maps: [..] Table(string, s64);
};

#load "src/data.jai";
#load "src/datetime.jai";
#load "src/handlers.jai";
#load "src/serialize.jai";
#load "src/deserialize.jai";
#load "src/parser.jai";
#load "src/lexer.jai";
#load "src/modify_type_info.jai";

#scope_module // Scope is needed to avoid exposing named imports
#import "Basic";
#import "Hash_Table";
#import "String";
Math              :: #import "Math";
Reflection        :: #import "Reflection";
Text_File_Handler :: #import "Text_File_Handler";
Unicode           :: #import "Unicode";
