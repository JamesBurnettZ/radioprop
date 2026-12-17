// Short forms for telling Godot about a class.
#pragma once
#include "model.hpp"

// Every plain setting is bound the same way. Hidden ones are not saved.
#define BIND_AS(cls, variant_type, name, usage)                                        \
	ClassDB::bind_method(D_METHOD("set_" #name, "value"), &cls::set_##name);           \
	ClassDB::bind_method(D_METHOD("get_" #name), &cls::get_##name);                    \
	ADD_PROPERTY(PropertyInfo(variant_type, #name, PROPERTY_HINT_NONE, "", usage), "set_" #name, "get_" #name)
#define BIND(cls, variant_type, name) BIND_AS(cls, variant_type, name, PROPERTY_USAGE_DEFAULT)
#define STATIC(cls, name, ...) ClassDB::bind_static_method(#cls, D_METHOD(#name, ##__VA_ARGS__), &cls::name)
