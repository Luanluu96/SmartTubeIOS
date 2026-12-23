#ifndef SMARTTUBE_PYTHON_BRIDGE_H
#define SMARTTUBE_PYTHON_BRIDGE_H

#ifdef __cplusplus
extern "C" {
#endif

/// Initializes the embedded Python 3.13 runtime on iOS once.
/// Returns 1 on success, 0 on failure.
int st_init_python(
    const char *python_home,
    const char *dynload_path,
    const char *ytdlp_zip_path
);

/// Acquires the Python GIL for the current thread (for safe `PythonKit` calls off the main thread).
int st_python_gil_enter(void);

/// Releases the Python GIL previously acquired by `st_python_gil_enter()`.
void st_python_gil_exit(int state);

#ifdef __cplusplus
}
#endif

#endif /* SMARTTUBE_PYTHON_BRIDGE_H */
