#scope_module
Compiler :: #import "Compiler";

collect_types :: (info: *Type_Info, result: *[..]Type) #compile_time {
    if info.type == .ANY || info.type == .VOID return;
    if !array_add_if_unique(result, Compiler.get_type(info)) return;

    if info.type == {
    case .STRUCT;
        for info.(*Type_Info_Struct).members {
            if it.flags & (.CONSTANT | .IMPORTED) continue;
            collect_types(it.type, result);
        }
    case .VARIANT; collect_types(info.(*Type_Info_Variant).variant_of, result);
    case .ARRAY;   collect_types(info.(*Type_Info_Array).element_type, result);
    case .POINTER; collect_types(info.(*Type_Info_Pointer).pointer_to, result);
    }
}

types_for :: ($T: Type, $Extras: []Type = Type.[]) -> types:[..]Type=[..]Type.{} #compile_time {
    result: [..]Type;
    for Extras collect_types(cast(*Type_Info, it), *result);
    collect_types(type_info(T), *result);
    return result;
}

// The local aliases below take precedence. The selected signature must match exactly.
handler :: (args: ..Any) {}

// Overload resolution requires a constant T. Expand Case once per type with a literal index.
for_each_type :: (types: []Type) -> code:string="" #compile_time {
    builder: String_Builder;
    for types print(*builder, "{ T :: Types[%]; #insert,scope() Case; }\n", it_index);
    return builder_to_string(*builder);
}

generate_type_to_value :: ($Input: Type, $Extras: []Type, $caller: Scope) -> writer:=default_type_to_value #compile_time {
    #if #insert,scope(caller) #code #exists(custom_to_value) {
        Types :: #run types_for(Input, Extras);
        handler :: caller.custom_to_value;

        return (input: Any) -> ok:=false, value:Value=.{} {
            slot := input.value_pointer;
            Case :: #code {
                Handler :: #procedure_of_call handler(slot.(*T).*);
                Expected :: #type (T) -> bool, Value;
                #assert type_of(Handler) != (#type (T) -> bool, Value #no_context) "Remove #no_context from custom_to_value";
                #if type_of(Handler) == Expected if input.type == type_info(T) {
                    ok, value := Handler(slot.(*T).*);
                    return ok, value;
                }
            }
            if slot {
                #insert #run for_each_type(Types);
            }

            ok, value := default_type_to_value(input);
            return ok, value;
        };
    }
    return;
}

generate_value_to_type :: ($Target: Type, $caller: Scope) -> reader:=default_value_to_type #compile_time {
    #if #insert,scope(caller) #code #exists(custom_from_value) {
        Types :: #run types_for(Target);
        handler :: caller.custom_from_value;

        return (value: Value, output: Any, name:string, parent:string) -> ok:=false {
            slot := output.value_pointer; assert(slot != null);
            Case :: #code {
                Handler :: #procedure_of_call handler(value, slot.(*T), name, parent);
                Expected :: #type (Value, *T, string, string) -> bool;
                #assert type_of(Handler) != (#type (Value, *T, string, string) -> bool #no_context) "Remove #no_context from custom_from_value";
                #if type_of(Handler) == Expected if output.type == type_info(T) {
                    return Handler(value, slot.(*T), name, parent);
                }
            }
            #insert #run for_each_type(Types);

            return default_value_to_type(value, output, name, parent);
        };
    }
    return;
}

Date_Types :: Type.[Chrono, Time, Date, DateTime, DateTimeOffset];

#scope_export
Value_Handlers :: struct {
    custom_to_value :: (input: Value) -> ok:=false, value:Value=.{} {
        return true, input;
    }

    custom_from_value :: (v: Value, output: *Value, name:string, parent:string) -> ok:=false {
        output.* = copy(v);
        return true;
    }
}

Date_Handlers :: struct {
    custom_to_value :: (input: $T/Date_Types) -> ok:=false, value:Value=.{} {
        #if T == Chrono         return true, .{kind=.DATETIME, datetime=input};
        #if T == Time           return true, .{kind=.DATETIME, datetime=.{kind=.LOCAL_TIME,      time=input}};
        #if T == Date           return true, .{kind=.DATETIME, datetime=.{kind=.LOCAL_DATE,      date=input}};
        #if T == DateTime       return true, .{kind=.DATETIME, datetime=.{kind=.LOCAL_DATETIME,  datetime=input}};
        #if T == DateTimeOffset return true, .{kind=.DATETIME, datetime=.{kind=.OFFSET_DATETIME, datetime_offset=input}};
    }

    custom_from_value :: (v: Value, output: *$T/Date_Types, name:string, parent:string) -> ok:=false {
        if v.kind != .DATETIME return default_value_to_type(v, output.*, name, parent);
        d := v.datetime;
        #if T == Chrono         { output.* = d; return true; }
        #if T == Time           if d.kind == .LOCAL_TIME      { output.* = d.time;            return true; }
        #if T == Date           if d.kind == .LOCAL_DATE      { output.* = d.date;            return true; }
        #if T == DateTime       if d.kind == .LOCAL_DATETIME  { output.* = d.datetime;        return true; }
        #if T == DateTimeOffset if d.kind == .OFFSET_DATETIME { output.* = d.datetime_offset; return true; }
        return_with_error("Unexpected datetime kind % for %.%", d.kind, parent, name);
    }
}

// The Value must outlive the by-value format argument and the number it references.
Format_Handlers :: struct {
    custom_to_value :: (input: FormatInt) -> ok:=false, value:Value=.{} {
        return true, copy(Value.{kind=.FORMAT_INT, format_int=*input});
    }

    custom_to_value :: (input: FormatFloat) -> ok:=false, value:Value=.{} {
        return true, copy(Value.{kind=.FORMAT_FLOAT, format_float=*input});
    }
}

using Value_Handlers;
using Date_Handlers;
using Format_Handlers;
