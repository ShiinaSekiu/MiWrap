package moe.sekiu.usbinstall;

import android.app.Application;
import android.net.Uri;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.Process;
import android.os.SystemClock;
import android.util.Log;

import java.io.File;
import java.io.FileOutputStream;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;

public final class Bootstrap {
    private static final String TAG = "UsbInstallBootstrap";
    private static final String PACKAGE = "com.miui.securitycenter";
    private static final String KEY = "security_adb_install_enable";
    private static final Uri PROVIDER = Uri.parse("content://com.miui.securitycenter.remoteprovider");
    private static final long READY_TIMEOUT_MS = 25000;
    private static final AtomicBoolean completed = new AtomicBoolean();

    private final File directory;
    private final String token;
    private final String mode;

    private Bootstrap(File directory, String token, String mode) {
        this.directory = directory;
        this.token = token;
        this.mode = mode;
    }

    public static void main(String[] args) throws Exception {
        if (args.length < 4 || !"android.app.ActivityThread".equals(args[3])) {
            throw new IllegalArgumentException("Unsupported original entry point");
        }
        if (!"check".equals(args[2]) && !"write".equals(args[2])) {
            throw new IllegalArgumentException("Unsupported operation");
        }
        if (!args[1].matches("[A-Za-z0-9._-]{1,80}")) {
            throw new IllegalArgumentException("Invalid run token");
        }
        Bootstrap run = new Bootstrap(new File(args[0]), args[1], args[2]);
        Thread operation = new Thread(run::awaitApplication, "usb-install-bootstrap");
        operation.setDaemon(true);
        operation.start();

        // 原始 startSeq 等参数必须交还同一 PID 内的正常 ActivityThread。
        String[] originalArgs = Arrays.copyOfRange(args, 4, args.length);
        try {
            Class<?> activityThread = Class.forName("android.app.ActivityThread");
            Method main = activityThread.getMethod("main", String[].class);
            main.invoke(null, (Object) originalArgs);
        } catch (InvocationTargetException e) {
            Throwable cause = e.getCause();
            run.result("error", "ORIGINAL_ENTRY_FAILED", null, null, false,
                    cause == null ? e.getClass().getName() : cause.getClass().getName());
            if (cause instanceof Error) throw (Error) cause;
            if (cause instanceof Exception) throw (Exception) cause;
            throw new RuntimeException(cause);
        } catch (Exception e) {
            run.result("error", "ORIGINAL_ENTRY_FAILED", null, null, false, e.getClass().getName());
            throw e;
        }
    }

    private boolean active() {
        return directory.isDirectory() && new File(directory, "active").isFile();
    }

    private void awaitApplication() {
        boolean attached = false;
        try {
            Method currentApplication = Class.forName("android.app.ActivityThread")
                    .getMethod("currentApplication");
            long deadline = SystemClock.uptimeMillis() + READY_TIMEOUT_MS;
            Application application = null;
            Looper mainLooper = null;
            while (active() && SystemClock.uptimeMillis() < deadline) {
                application = (Application) currentApplication.invoke(null);
                mainLooper = Looper.getMainLooper();
                if (application != null && mainLooper != null) break;
                SystemClock.sleep(25);
            }
            if (!active()) return;
            if (application == null || mainLooper == null) {
                result("error", "APPLICATION_READY_TIMEOUT", null, null, false, "");
                return;
            }

            // 等当前 bindApplication 消息完成，避免在 Application.onCreate 中途操作。
            CountDownLatch ready = new CountDownLatch(1);
            if (!new Handler(mainLooper).post(ready::countDown)
                    || !ready.await(Math.max(1, deadline - SystemClock.uptimeMillis()),
                            TimeUnit.MILLISECONDS)) {
                result("error", "MAIN_LOOP_NOT_READY", null, null, false, "");
                return;
            }
            attached = true;
            if (!active()) return;
            application = (Application) currentApplication.invoke(null);
            if (application == null || Process.myUid() != 1000
                    || !PACKAGE.equals(application.getPackageName())) {
                result("error", "UNEXPECTED_APP_IDENTITY", null, null, attached, "");
                return;
            }

            boolean before = read(application);
            if ("write".equals(mode)) {
                if (!active()) return;
                Bundle extras = arguments();
                extras.putBoolean("value", true);
                application.getContentResolver().call(PROVIDER, "callPreference", "SET", extras);
            }
            boolean after = read(application);
            String status = "write".equals(mode) && !after ? "error" : "ok";
            result(status, "ok".equals(status) ? "COMPLETED" : "READBACK_NOT_ENABLED",
                    before, after, attached, "");
        } catch (Throwable e) {
            result("error", "PROVIDER_OR_BOOTSTRAP_ERROR", null, null, attached,
                    e.getClass().getName());
        }
    }

    private static Bundle arguments() {
        Bundle extras = new Bundle();
        extras.putInt("type", 1);
        extras.putString("key", KEY);
        return extras;
    }

    @SuppressWarnings("deprecation") // Bundle.get(String) 仅用于类型校验；typed getter 无法区分键缺失与类型不符
    private static boolean read(Application application) {
        Bundle extras = arguments();
        extras.putBoolean("default", false);
        Bundle reply = application.getContentResolver().call(PROVIDER, "callPreference", "GET", extras);
        if (reply == null || !(reply.get(KEY) instanceof Boolean)) {
            throw new IllegalStateException("Provider returned no boolean value");
        }
        return reply.getBoolean(KEY);
    }

    private void result(String status, String code, Boolean before, Boolean after,
                        boolean attached, String errorClass) {
        if (!active() || !completed.compareAndSet(false, true)) return;
        String body = "protocol=1\n"
                + "token=" + token + "\n"
                + "status=" + status + "\n"
                + "code=" + code + "\n"
                + "pid=" + Process.myPid() + "\n"
                + "uid=" + Process.myUid() + "\n"
                + "attached=" + attached + "\n"
                + "before=" + (before == null ? "unknown" : before) + "\n"
                + "after=" + (after == null ? "unknown" : after) + "\n"
                + "error_class=" + errorClass + "\n";
        try {
            File temporary = new File(directory, "result.tmp");
            File destination = new File(directory, "result");
            try (FileOutputStream stream = new FileOutputStream(temporary)) {
                stream.write(body.getBytes(StandardCharsets.UTF_8));
                stream.getFD().sync();
            }
            if (!temporary.renameTo(destination)) throw new IllegalStateException("Result rename failed");
            Log.i(TAG, "operation=" + status + " code=" + code + " attached=" + attached);
        } catch (Throwable e) {
            // 控制端已经清理目录时，不让回传错误杀死真实应用进程。
            Log.e(TAG, "Cannot deliver result: " + e.getClass().getName());
        }
    }
}
