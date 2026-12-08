package org.example.offlinecounter;

import android.app.Activity;
import android.os.Bundle;
import android.widget.Button;
import java.io.FileOutputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;

public class Counter extends Activity {
    private int count = 0;
    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        Button button = new Button(this);
        button.setText("Increment test counter");
        button.setOnClickListener(view -> { count++; record(); });
        setContentView(button);
        record();
    }
    private void record() {
        try (FileOutputStream file = openFileOutput("count", MODE_PRIVATE)) {
            file.write(Integer.toString(count).getBytes(StandardCharsets.US_ASCII));
        } catch (IOException error) {
            throw new IllegalStateException(error);
        }
    }
}
