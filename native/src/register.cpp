// Tells Godot about the classes when the library is loaded.
#include "model.hpp"

#include <godot_cpp/godot.hpp>

static void initialize(ModuleInitializationLevel level) {
	if (level != MODULE_INITIALIZATION_LEVEL_SCENE) {
		return;
	}
	GDREGISTER_ABSTRACT_CLASS(Propagation);
	GDREGISTER_ABSTRACT_CLASS(LineOfSight);
	GDREGISTER_ABSTRACT_CLASS(AntennaPattern);
	GDREGISTER_ABSTRACT_CLASS(Cable);
	GDREGISTER_ABSTRACT_CLASS(Regulations);
	GDREGISTER_CLASS(EnvSettings);
	GDREGISTER_CLASS(StationConfig);
	GDREGISTER_CLASS(TerrainData);
	GDREGISTER_CLASS(Vegetation);
	GDREGISTER_ABSTRACT_CLASS(TerrainGenerator);
	GDREGISTER_ABSTRACT_CLASS(TerrainLoader);
	GDREGISTER_ABSTRACT_CLASS(DemImport);
	GDREGISTER_ABSTRACT_CLASS(Gps);
	GDREGISTER_ABSTRACT_CLASS(AppMemory);
	GDREGISTER_ABSTRACT_CLASS(ItmBridge);
	GDREGISTER_CLASS(LinkBudget);
	GDREGISTER_ABSTRACT_CLASS(CoverageJob);
	GDREGISTER_CLASS(Heatmap);
	GDREGISTER_CLASS(Reach);
}

static void uninitialize(ModuleInitializationLevel level) {}

extern "C" GDExtensionBool GDE_EXPORT radioprop_native_init(GDExtensionInterfaceGetProcAddress get_proc,
		GDExtensionClassLibraryPtr library, GDExtensionInitialization *init) {
	GDExtensionBinding::InitObject obj(get_proc, library, init);
	obj.register_initializer(initialize);
	obj.register_terminator(uninitialize);
	obj.set_minimum_library_initialization_level(MODULE_INITIALIZATION_LEVEL_SCENE);
	return obj.init();
}
