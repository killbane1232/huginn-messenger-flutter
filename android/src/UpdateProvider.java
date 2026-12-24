package com.huginn.rustclient;

import android.content.ContentProvider;
import android.content.ContentValues;
import android.content.Context;
import android.database.Cursor;
import android.database.MatrixCursor;
import android.net.Uri;
import android.os.ParcelFileDescriptor;
import android.provider.OpenableColumns;
import java.io.File;
import java.io.FileNotFoundException;
import java.io.IOException;

// Only the installer receives a temporary read grant for one exact APK URI.
public final class UpdateProvider extends ContentProvider {
    static final String APK = "application/vnd.android.package-archive";

    static File directory(Context context) throws IOException {
        File dir = new File(context.getCacheDir().getCanonicalFile(), "huginn-updates");
        if ((!dir.mkdir() && !dir.isDirectory()) || !dir.equals(dir.getCanonicalFile()))
            throw new IOException("Invalid update directory");
        return dir;
    }

    static Uri uri(Context context, File apk) throws IOException {
        if (!directory(context).equals(apk.getParentFile()) || !apk.isFile()
                || !apk.equals(apk.getCanonicalFile()) || !apk.getName().endsWith(".apk"))
            throw new FileNotFoundException();
        return new Uri.Builder().scheme("content").authority(context.getPackageName() + ".updates")
            .appendPath(apk.getName()).build();
    }

    private File resolve(Uri requested) throws FileNotFoundException {
        String name = requested.getLastPathSegment();
        if (name == null || name.indexOf('/') >= 0 || name.indexOf('\0') >= 0)
            throw new FileNotFoundException();
        try {
            File apk = new File(directory(getContext()), name);
            if (uri(getContext(), apk).equals(requested)) return apk;
        } catch (IOException ignored) { }
        throw new FileNotFoundException();
    }

    @Override public boolean onCreate() { return true; }
    @Override public String getType(Uri uri) { return APK; }
    @Override public ParcelFileDescriptor openFile(Uri uri, String mode) throws FileNotFoundException {
        if (!"r".equals(mode)) throw new FileNotFoundException();
        return ParcelFileDescriptor.open(resolve(uri), ParcelFileDescriptor.MODE_READ_ONLY);
    }
    @Override public Cursor query(Uri uri, String[] projection, String where,
            String[] args, String order) {
        File apk;
        try { apk = resolve(uri); } catch (FileNotFoundException e) { return null; }
        if (projection == null)
            projection = new String[]{OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE};
        MatrixCursor cursor = new MatrixCursor(projection, 1);
        MatrixCursor.RowBuilder row = cursor.newRow();
        for (String column : projection) {
            if (OpenableColumns.DISPLAY_NAME.equals(column)) row.add(apk.getName());
            else if (OpenableColumns.SIZE.equals(column)) row.add(apk.length());
            else row.add(null);
        }
        return cursor;
    }
    @Override public Uri insert(Uri uri, ContentValues values) {
        throw new UnsupportedOperationException();
    }
    @Override public int update(Uri uri, ContentValues values, String where, String[] args) {
        throw new UnsupportedOperationException();
    }
    @Override public int delete(Uri uri, String where, String[] args) {
        throw new UnsupportedOperationException();
    }
}
