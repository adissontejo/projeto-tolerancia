package br.ufrn.imd.imdtravel;

import org.springframework.boot.SpringApplication;
import org.springframework.boot.autoconfigure.SpringBootApplication;
import org.springframework.scheduling.annotation.EnableScheduling;

@SpringBootApplication
@EnableScheduling
public class IMDTravelApplication {

	public static void main(String[] args) {
		SpringApplication.run(IMDTravelApplication.class, args);
	}

}
