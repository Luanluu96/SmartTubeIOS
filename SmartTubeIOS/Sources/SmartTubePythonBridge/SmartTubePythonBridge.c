#include "SmartTubePythonBridge.h"
#include <TargetConditionals.h>
#include <stdlib.h>
#include <string.h>

#if TARGET_OS_IOS
#include <Python/Python.h>
#include <pthread.h>

static pthread_mutex_t g_py_init_mutex = PTHREAD_MUTEX_INITIALIZER;
static int g_py_initialized = 0;

int st_init_python(
    const char *python_home,
    const char *dynload_path,
    const char *ytdlp_zip_path
) {
    pthread_mutex_lock(&g_py_init_mutex);
    if (g_py_initialized) {
        pthread_mutex_unlock(&g_py_init_mutex);
        return 1;
    }

    if (!python_home || !dynload_path || !ytdlp_zip_path) {
        pthread_mutex_unlock(&g_py_init_mutex);
        return 0;
    }

    PyConfig config;
    PyConfig_InitIsolatedConfig(&config);
    config.write_bytecode = 0;
    config.use_environment = 0;
    config.module_search_paths_set = 1;

    const char *search_paths[3] = { ytdlp_zip_path, dynload_path, python_home };
    for (int i = 0; i < 3; i++) {
        wchar_t *wpath = Py_DecodeLocale(search_paths[i], NULL);
        if (!wpath) {
            PyConfig_Clear(&config);
            pthread_mutex_unlock(&g_py_init_mutex);
            return 0;
        }
        PyStatus path_status = PyWideStringList_Append(&config.module_search_paths, wpath);
        PyMem_RawFree(wpath);
        if (PyStatus_Exception(path_status)) {
            PyConfig_Clear(&config);
            pthread_mutex_unlock(&g_py_init_mutex);
            return 0;
        }
    }

    PyStatus status = Py_InitializeFromConfig(&config);
    PyConfig_Clear(&config);
    if (PyStatus_Exception(status)) {
        pthread_mutex_unlock(&g_py_init_mutex);
        return 0;
    }

    // Release the main thread GIL so background Swift tasks using PythonKit can acquire it via st_python_gil_enter.
    PyEval_SaveThread();
    g_py_initialized = 1;
    pthread_mutex_unlock(&g_py_init_mutex);
    return 1;
}

int st_python_gil_enter(void) {
    return (int)PyGILState_Ensure();
}

void st_python_gil_exit(int state) {
    PyGILState_Release((PyGILState_STATE)state);
}

#else

int st_init_python(
    const char *python_home,
    const char *dynload_path,
    const char *ytdlp_zip_path
) {
    (void)python_home;
    (void)dynload_path;
    (void)ytdlp_zip_path;
    return 0;
}

int st_python_gil_enter(void) {
    return 0;
}

void st_python_gil_exit(int state) {
    (void)state;
}

#endif
